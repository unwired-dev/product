import Foundation
import MailDomain

extension IMAPState {
  struct History: Codable {
    struct Segment: Codable {
      let name: String
      let count: Int
      let newest: String?
      // No row is `unidentified`. Older apps save no such mark and drop it from what they write.
      var identified: Bool?
    }
    let folder: String
    let uidValidity: UInt32
    var top, above, below: UInt32
    var total: Int
    var segments: [Segment] = []
    var checking: Int?
    // The folder's UIDNEXT when it was last read. `top` follows only once a check has ended.
    var next: UInt32?
    var complete, addressed: Bool?
    // The UIDs below `top` still to read again. A message can arrive there: some servers count UIDs
    // once for all folders and keep a message's UID when it moves. The React Native app ignores
    // this, and would download the folder twice if `above` and `below` said it.
    var rereading: Reread?
    struct Reread: Codable {
      let above, below: UInt32
      // How many messages the folder held at every page of a read of all of it.
      var total: Int?
    }
    // How many messages the server counted but did not list when all of the folder was last reread
    // and did not change meanwhile.
    var unlisted: Int?
    var bodies: [String]?
    // Departures confirmed while an encrypted segment could not be read, or by an expunge check of
    // one segment. Any segment can hold another copy, so these and `missed` stay until every one
    // is read.
    var departed: [UInt32]?
    // Its other changes, oldest first.
    var missed: [Missed]?
    struct Missed: Codable {
      let uid: UInt32
      let revision: Revision
    }

    var valid: Bool {
      uidValidity > 0 && above > 0 && top >= below && below >= above && total >= 0
        && departed?.allSatisfy({ $0 > 0 && $0 < top }) != false
        && checking.map { segments.indices.contains($0) } != false
        && rereading.map { $0.above > 0 && $0.below > $0.above && $0.below <= top } != false
        && segments.allSatisfy { (1...500).contains($0.count) }
    }

    /// Whether it has read this message's place, and so can list the message.
    func lists(_ message: Message) -> Bool {
      uidValidity == message.uidValidity && folder.utf8.elementsEqual(message.folder.utf8)
        && lists(message.uid)
    }
    func lists(_ uid: UInt32) -> Bool { uid < above || (below..<top).contains(uid) }

    /// Names a folder under one UIDVALIDITY, by the exact bytes of its name.
    static func place(_ folder: String, _ validity: UInt32) -> Data {
      Data("\(validity).\(folder)".utf8)
    }
    var place: Data { Self.place(folder, uidValidity) }

    var saved: Int { segments.reduce(0) { $0 + $1.count } }

    func page(_ index: Int, from store: any GmailHistoryStore) async throws -> [Message] {
      corrected(try await read(index, from: store))
    }

    fileprivate var departedIDs: Set<String> {
      Set((departed ?? []).map { "\(uidValidity).\($0).\(folder)" })
    }

    fileprivate func read(
      _ index: Int, from store: any GmailHistoryStore, files: [String: String] = [:]
    ) async throws -> [Message] {
      guard segments.indices.contains(index) else { return [] }
      let segment = segments[index]
      let text =
        if let new = files[segment.name] { new } else {
          try await store.segment(segment.name)
        }
      let messages = try JSONDecoder().decode([Message].self, from: Data(text.utf8))
      guard messages.count == segment.count,
        messages.allSatisfy({
          $0.valid && $0.uidValidity == uidValidity && $0.folder.utf8.elementsEqual(folder.utf8)
        })
      else { throw MailboxFailure.unavailable }
      return messages
    }

    fileprivate func corrected(_ messages: [Message]) -> [Message] {
      let gone = Set(departed ?? [])
      let missed = Dictionary(grouping: missed ?? [], by: \.uid)
      return messages.map { row in
        var row = row
        for change in missed[row.uid] ?? [] { change.revision.apply(to: &row) }
        if gone.contains(row.uid) { Revision.departed.apply(to: &row) }
        return row
      }
    }
  }

  /// The mail that this state lists beside its folders: what left the newest Inbox mail and Snoozed
  /// needs, or can, and what moved to a folder that was not read since.
  var aside: [Message] {
    (snoozedMail ?? []) + (leavingMail ?? []) + (arrivals ?? []).compactMap(\.moved)
  }

  /// The messages of `earlier` that neither a folder's list nor its history names any more.
  /// `files` are the parts of the history that this state saves. Nothing looks for the messages in
  /// `expunged`, which the server no longer has. A part that cannot be read now is kept for the next
  /// commit.
  mutating func left(
    since earlier: Self, expunged: Set<String>, files: [String: String],
    store: any GmailHistoryStore
  ) async -> Set<String> {
    var ids = Set((earlier.mailboxes.flatMap(\.cache.messages) + earlier.aside).map(\.id))
    let kept = Set((history ?? []).flatMap { $0.segments.map(\.name) })
    unopened = nil
    let passes = Dictionary((history ?? []).map { ($0.place, $0) }, uniquingKeysWith: { $1 })
    for var old in (earlier.history ?? []) + (earlier.unopened ?? []) {
      let pass = passes[old.place]
      if let pass { ids.formUnion(pass.departedIDs.subtracting(old.departedIDs)) }
      // The React Native app names the bodies of messages that only the history lists.
      ids.formUnion(Set(old.bodies ?? []).subtracting(pass?.bodies ?? []))
      var unread = [History.Segment]()
      for index in old.segments.indices where !kept.contains(old.segments[index].name) {
        do {
          let rows = try await old.read(index, from: store)
          ids.formUnion(rows.filter { $0.left != true }.map(\.id))
        } catch { unread.append(old.segments[index]) }
      }
      if !unread.isEmpty {
        (old.segments, old.checking, old.bodies) = (unread, nil, nil)
        unopened = (unopened ?? []) + [old]
      }
    }
    ids.subtract(expunged)
    let listed = await listed(ids, files: files, store: store)
    return ids.subtracting(listed).union(expunged)
  }

  /// Those of `ids` that `named` finds, or that are `aside`.
  func listed(_ ids: Set<String>, files: [String: String] = [:], store: any GmailHistoryStore) async
    -> Set<String>
  {
    let beside = ids.intersection(aside.map(\.id))
    return beside.union(await named(ids.subtracting(beside), files: files, store: store))
  }

  /// Those of `ids` that a folder's list or its history names. A part of a history that cannot be
  /// read names none: a body that goes too early is downloaded again, but one that nothing names
  /// would stay.
  func named(_ ids: Set<String>, files: [String: String], store: any GmailHistoryStore) async
    -> Set<String>
  {
    var named = ids.intersection(mailboxes.flatMap { $0.cache.messages.map(\.id) })
    let places = Dictionary(grouping: ids.subtracting(named).compactMap { Self.place(of: $0) }) {
      History.place($0.folder, $0.validity)
    }
    for pass in history ?? [] {
      guard let places = places[pass.place] else { continue }
      var sought = Set(
        places.filter { pass.lists($0.uid) }.map { "\($0.validity).\($0.uid).\($0.folder)" }
      ).subtracting(pass.departedIDs)
      // First the parts in memory: the rows of a part that changed are most likely there.
      let (new, saved) = pass.segments.indices.reduce(into: ([Int](), [Int]())) {
        if files[pass.segments[$1].name] != nil { $0.0.append($1) } else { $0.1.append($1) }
      }
      for index in new + saved where !sought.isEmpty {
        guard let rows = try? await pass.read(index, from: store, files: files) else { continue }
        let found = sought.intersection(rows.filter { $0.left != true }.map(\.id))
        named.formUnion(found)
        sought.subtract(found)
      }
    }
    return named
  }

  var names: Set<String> {
    Set(((history ?? []) + (unopened ?? [])).flatMap { $0.segments.map(\.name) })
  }

  enum Revision: Codable, Equatable {
    case departed, draft, action(Action), flags(unread: Bool, flagged: Bool?, draft: Bool?)

    static func flags(of row: Message) -> Self {
      .flags(unread: row.unread, flagged: row.flagged, draft: row.draft)
    }

    func apply(to row: inout Message) {
      switch self {
      case .departed:
        row.left = true
        row.recipients = []
      case .draft: row.draft = true
      case .action(let action): action.apply(to: &row)
      case .flags(let unread, let flagged, let draft):
        row.unread = unread
        row.flagged = flagged
        row.draft = draft
      }
    }
  }

  mutating func settleHistory(_ settlement: Settlement, store: any GmailHistoryStore) async throws
    -> [String: String]
  {
    let message = settlement.item.message
    let revision: Revision =
      settlement.draft
      ? .draft : settlement.departed ? .departed : .action(settlement.item.action)
    return try await reviseHistory(
      message.folder, validity: message.uidValidity, changes: [message.uid: revision], store: store)
  }

  // Refresh and queue settlement publish changed pages with the same revision as the window.
  mutating func reviseHistory(
    _ folder: String, validity: UInt32, changes: [UInt32: Revision],
    store: any GmailHistoryStore
  ) async throws -> [String: String] {
    guard
      let index = history?.firstIndex(where: {
        $0.uidValidity == validity && $0.folder.utf8.elementsEqual(folder.utf8)
      }), var pass = history?[index]
    else { return [:] }
    // All flags of a row replace what it missed before.
    var remaining = Dictionary(grouping: pass.missed ?? [], by: \.uid).mapValues {
      $0.map(\.revision)
    }
    for (uid, change) in changes where uid < pass.top {
      if case .flags = change { remaining[uid] = nil }
      remaining[uid, default: []].append(change)
    }
    for uid in pass.departed ?? [] { remaining[uid] = [.departed] }
    guard !remaining.isEmpty else { return [:] }
    for (uid, changes) in remaining where changes.contains(.departed) {
      pass.bodies?.removeAll { $0 == "\(validity).\(uid).\(folder)" }
    }
    var files = [String: String]()
    var skipped = false
    var departures = [Message]()
    for page in pass.segments.indices {
      let saved: [Message]
      do { saved = try await pass.read(page, from: store) } catch MailboxFailure.unavailable,
        is DecodingError
      {
        skipped = true
        continue
      }
      var rows = pass.corrected(saved)
      for row in rows.indices {
        guard let changes = remaining[rows[row].uid] else { continue }
        if changes.contains(.departed) {
          // History may know the Message-ID that a pre-upgrade window lacked.
          // Record it at confirmation, before this row becomes a tombstone.
          if folder == "INBOX",
            relocations?.contains(where: { $0.from == rows[row].id }) != true
          {
            departures.append(rows[row])
          }
          identify([rows[row]])
        }
        for change in changes { change.apply(to: &rows[row]) }
      }
      if rows != saved {
        pass.segments[page] = try History.segment(
          rows, identified: pass.segments[page].identified, files: &files)
      }
    }
    if !departures.isEmpty, let box = mailboxes.firstIndex(where: { $0.name == "INBOX" }) {
      mailboxes[box].cache.remember(departures)
    }
    let missing = skipped ? remaining.sorted { $0.key < $1.key } : []
    let departed = missing.filter { $0.value.contains(.departed) }.map(\.key)
    let missed = missing.filter { !$0.value.contains(.departed) }.flatMap { uid, changes in
      changes.map { History.Missed(uid: uid, revision: $0) }
    }
    pass.departed = departed.isEmpty ? nil : departed
    pass.missed = missed.isEmpty ? nil : missed
    history?[index] = pass
    return files
  }
}

extension IMAPState.History {
  static func segment(
    _ rows: [IMAPState.Message], identified: Bool? = nil, files: inout [String: String]
  ) throws -> Segment {
    let name = UUID().uuidString.lowercased().replacing("-", with: "")
    files[name] = String(decoding: try JSONEncoder().encode(rows), as: UTF8.self)
    return .init(
      name: name, count: rows.count, newest: rows.map(\.receivedAt).max(), identified: identified)
  }
}

/// The UIDs in the saved segments of the folder that is read again. A segment's file never changes,
/// so each is decoded once and not for every page.
actor SegmentIndex {
  struct UIDs { var listed = Set<UInt32>(), left = Set<UInt32>() }
  private var saved = [String: UIDs]()
  private var failed = Set<String>()

  func failed(_ name: String) {
    saved[name] = nil
    failed.insert(name)
  }

  /// Nil when a segment failed to open for the first time, which can pass.
  func uids(of pass: IMAPState.History, from store: any GmailHistoryStore) async throws -> [UIDs]? {
    let names = Set(pass.segments.map(\.name))
    saved = saved.filter { names.contains($0.key) }
    failed.formIntersection(names)
    var result = [UIDs]()
    for (index, segment) in pass.segments.enumerated() {
      var uids = saved[segment.name] ?? .init()
      if saved[segment.name] == nil {
        let rows: [IMAPState.Message]
        do { rows = try await pass.read(index, from: store) } catch {
          guard error is DecodingError || error as? MailboxFailure == .unavailable,
            failed.insert(segment.name).inserted
          else { throw error }
          return nil
        }
        failed.remove(segment.name)
        for row in rows {
          if row.left == true { uids.left.insert(row.uid) } else { uids.listed.insert(row.uid) }
        }
        saved[segment.name] = uids
      }
      result.append(uids)
    }
    return result
  }
}

extension IMAPReader {
  private struct Page: Decodable {
    let uidValidity, uidNext, below: UInt32
    let total: Int
    let messages: [Envelope]
    let present: [UInt32]
  }

  // One bounded page and one CAS. An expunge pass checks one saved segment
  // at a time and replaces its file only in the same commit as the cursor.
  func backfill(_ state: inout IMAPState, folder: String, store: any GmailHistoryStore)
    async throws -> (files: [String: String], settled: Bool)
  {
    let original = state
    var previous = state.history?.first { $0.folder.utf8.elementsEqual(folder.utf8) }
    var known = [IMAPState.Message]()
    var reread = [SegmentIndex.UIDs]()
    if let pass = previous {
      do {
        if let index = pass.checking {
          known = try await pass.page(index, from: store)
        } else if let range = pass.rereading {
          previous?.above = range.above
          previous?.below = range.below
          guard let uids = try await segments.uids(of: pass, from: store) else {
            return ([:], false)
          }
          reread = uids
        }
      } catch MailboxFailure.unavailable, is DecodingError {
        // Replace the broken pass only after the server returns a fresh first page.
        previous = nil
      }
    }
    let data = try await transport.imap(
      .history(
        folder, above: previous?.above ?? 1, below: previous?.below,
        known: known.map(\.uid)), session: nil)
    guard let page = try? JSONDecoder().decode(Page.self, from: data), page.uidValidity > 0,
      page.uidNext > 0, page.total >= 0
    else { throw MailboxFailure.unavailable }
    state.history?.removeAll { $0.folder.utf8.elementsEqual(folder.utf8) }
    state.mailboxes.removeAll {
      $0.name.utf8.elementsEqual(folder.utf8) && $0.cache.uidValidity != page.uidValidity
    }
    // The message of a move is there under a UID that is not known now.
    state.arrivals = state.arrivals?.map { arrival in
      arrival.folder.utf8.elementsEqual(folder.utf8) && arrival.uid(at: page.uidValidity) == nil
        ? .init(folder: folder, message: arrival.message, id: nil) : arrival
    }
    let unread = IMAPState.History(
      folder: folder, uidValidity: page.uidValidity,
      top: page.uidNext, above: 1, below: page.uidNext, total: page.total)
    if let previous, previous.uidValidity != page.uidValidity {
      // The page is from the old cursor. The next step reads the folder from its start.
      state.history = (state.history ?? []) + [unread]
      return ([:], false)
    }
    var history = previous ?? unread
    let checking = history.checking
    var files = [String: String]()
    if let index = checking {
      let present = Set(page.present)
      // One that left and came back is read again.
      let kept = known.filter { present.contains($0.uid) && $0.left != true }
      history.departed?.removeAll { present.contains($0) }
      let removed = known.filter { !present.contains($0.uid) }
      let removedIDs = Set(removed.map(\.id))
      if !removed.isEmpty {
        history.departed = Set(history.departed ?? [])
          .union(removed.map(\.uid).filter { $0 < history.top }).sorted()
      }
      state.identify(removed)
      // The window can lag behind history. Retire the same UIDs in both in this commit.
      if !removedIDs.isEmpty,
        let box = state.mailboxes.firstIndex(where: {
          $0.name.utf8.elementsEqual(folder.utf8) && $0.cache.uidValidity == page.uidValidity
        })
      {
        state.mailboxes[box].cache.remember(removed)
        state.mailboxes[box].cache.messages.removeAll { removedIDs.contains($0.id) }
      }
      // One that came back can wait for history to read it again.
      state.snoozedMail?.removeAll { removedIDs.contains($0.id) }
      state.leavingMail?.removeAll { removedIDs.contains($0.id) }
      history.bodies?.removeAll { removedIDs.contains($0) }
      if kept.isEmpty {
        history.segments.remove(at: index)
      } else if kept.count != known.count {
        history.segments[index] = try IMAPState.History.segment(
          kept, identified: history.segments[index].identified, files: &files)
      }
      let next = kept.isEmpty ? index : index + 1
      history.checking = next < history.segments.count ? next : nil
      if index > 0 && page.total < history.total && !history.segments.isEmpty {
        history.checking = 0
      }
    } else if history.below > history.above {
      guard page.below < history.below,
        page.messages.allSatisfy({
          $0.uid >= max(page.below, history.above) && $0.uid < history.below
        })
      else { throw MailboxFailure.unavailable }
      var rows = try IMAPState.rows(
        page.messages, folder: folder, validity: page.uidValidity,
        limit: 500, sent: state.folders.retainsRecipients(in: folder))
      // The window was read before this page. It can only report a later change if it agrees now.
      if let box = state.mailboxes.firstIndex(where: { $0.name.utf8.elementsEqual(folder.utf8) }) {
        let drafts = Dictionary(uniqueKeysWithValues: rows.map { ($0.uid, $0.draft) })
        for index in state.mailboxes[box].cache.messages.indices {
          let uid = state.mailboxes[box].cache.messages[index].uid
          if let draft = drafts[uid] { state.mailboxes[box].cache.messages[index].draft = draft }
        }
      }
      state.identifyWindow(folder, validity: page.uidValidity, from: rows)
      // So was what is kept for Snoozed.
      let found = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
      for index in state.snoozedMail?.indices ?? 0..<0 {
        guard let row = state.snoozedMail.flatMap({ found[$0[index].id] }) else { continue }
        state.snoozedMail?[index].unread = row.unread
        state.snoozedMail?[index].flagged = row.flagged
        state.snoozedMail?[index].draft = row.draft
      }
      let fresh = Set(rows.map(\.uid))
      state.returned(rows)
      if history.rereading != nil {
        let departed = fresh.intersection(history.departed ?? [])
        var listed = Set<UInt32>()
        for index in reread.indices.reversed() {
          let uids = reread[index]
          // One that left and came back takes the place of its old row.
          let back = fresh.filter {
            uids.left.contains($0) || uids.listed.contains($0) && departed.contains($0)
          }
          listed.formUnion(fresh.filter { uids.listed.contains($0) && !back.contains($0) })
          guard !back.isEmpty else { continue }
          let saved: [IMAPState.Message]
          do { saved = try await history.page(index, from: store) } catch MailboxFailure
            .unavailable,
            is DecodingError
          {
            // The next step reads this segment again before it asks the server.
            await segments.failed(history.segments[index].name)
            state = original
            return ([:], false)
          }
          let kept = saved.filter { !back.contains($0.uid) }
          let identified = history.segments[index].identified
          let segment =
            kept.isEmpty
            ? [] : [try IMAPState.History.segment(kept, identified: identified, files: &files)]
          history.segments.replaceSubrange(index...index, with: segment)
        }
        history.departed?.removeAll { departed.contains($0) }
        // One that left and came back before history knew can have changed meanwhile.
        let moved = Set((state.arrivals ?? []).compactMap(\.id))
        for row in rows where listed.contains(row.uid) && moved.contains(row.id) {
          history.missed?.removeAll { $0.uid == row.uid }
          history.missed = (history.missed ?? []) + [.init(uid: row.uid, revision: .flags(of: row))]
          // The window can be from before it left, too.
          guard
            let box = state.mailboxes.firstIndex(where: {
              $0.name.utf8.elementsEqual(folder.utf8)
            }),
            let index = state.mailboxes[box].cache.messages.firstIndex(where: { $0.id == row.id })
          else { continue }
          IMAPState.Revision.flags(of: row).apply(to: &state.mailboxes[box].cache.messages[index])
        }
        rows.removeAll { listed.contains($0.uid) }
      }
      // A row that stays still needs what its segment missed.
      let added = Set(rows.map(\.uid))
      history.missed?.removeAll { added.contains($0.uid) }
      if !rows.isEmpty {
        // A list loads the first segment first, so mail that a reread found goes between them by date.
        let end = history.segments.endIndex
        let places = Dictionary(grouping: rows) { row in
          history.rereading == nil
            ? end : history.segments.firstIndex { ($0.newest ?? "") < row.receivedAt } ?? end
        }
        for (place, rows) in places.sorted(by: { $0.key > $1.key }) {
          history.segments.insert(
            try IMAPState.History.segment(rows, identified: true, files: &files), at: place)
        }
        if rows.first?.recipients != nil { history.addressed = true }
      }
      let below = max(history.above, page.below)
      let read = below..<history.below
      state.arrivals?.removeAll {
        $0.folder.utf8.elementsEqual(folder.utf8)
          && $0.uid(at: page.uidValidity).map(read.contains) == true
      }
      history.below = below
      if let range = history.rereading {
        // What is short in a folder that changed meanwhile can be in a part already read.
        let total = range.total == page.total ? page.total : nil
        if history.below > history.above {
          history.rereading = .init(
            above: history.above, below: history.below, total: total)
        } else {
          if let total { history.unlisted = max(0, total - history.saved) }
          history.rereading = nil
        }
        history.above = history.top
        history.below = history.top
      }
    }
    history.total = page.total
    history.next = page.uidNext
    var settled = false
    if history.checking == nil && history.rereading == nil && history.below == history.above {
      if page.uidNext > history.top {
        history.above = history.top
        history.top = page.uidNext
        history.below = page.uidNext
      } else if checking == nil && history.saved > page.total {
        history.checking = 0
      } else if let arrival = state.arrivals?.first(where: {
        $0.folder.utf8.elementsEqual(folder.utf8) && $0.id == nil && $0.message.messageID != nil
      }) {
        // Counts need not show a message that moved here without a new UID. One each step.
        let copies = try await session {
          try await $0.copies(of: arrival.message, in: folder, at: page.uidValidity)
        }
        state.name(arrival, as: copies)
      } else if let uid = state.arrivals?.lazy.filter({ $0.folder.utf8.elementsEqual(folder.utf8) })
        .compactMap({ $0.uid(at: page.uidValidity) }).first(where: { $0 < history.top })
      {
        history.rereading = .init(above: uid, below: uid + 1)
      } else if history.saved + (history.unlisted ?? 0) < page.total && history.top > 1 {
        history.rereading = .init(above: 1, below: history.top, total: page.total)
      } else {
        history.unlisted = max(0, page.total - history.saved)
        history.complete = true
        settled = true
        state.arrivals?.removeAll { $0.folder.utf8.elementsEqual(folder.utf8) }
      }
    }
    state.history = (state.history ?? []) + [history]
    return (files, settled)
  }

  enum Identification {
    case read([String: String]), unchanged, renumbered
  }

  /// Reads Message-IDs that the folder's saved segments lack, or then its window, as the React
  /// Native app saved none. One bounded read and one commit, so an interruption repeats only that
  /// read. `skipped` gets the segments that cannot be read and the rows that got no answer.
  func identify(
    _ state: inout IMAPState, folder: String, skipping skipped: inout Set<String>,
    store: any GmailHistoryStore
  ) async throws -> Identification {
    if let place = state.history?.firstIndex(where: { $0.folder.utf8.elementsEqual(folder.utf8) }),
      var pass = state.history?[place],
      let index = pass.segments.firstIndex(where: {
        $0.identified != true && !skipped.contains($0.name)
      })
    {
      let saved: [IMAPState.Message]
      do { saved = try await pass.read(index, from: store) } catch MailboxFailure.unavailable,
        is DecodingError
      {
        skipped.insert(pass.segments[index].name)
        return .unchanged
      }
      var rows = saved
      guard
        try await identify(&rows, in: folder, validity: pass.uidValidity, skipping: &skipped)
      else { return .renumbered }
      var files = [String: String]()
      if rows != saved {
        pass.segments[index] = try IMAPState.History.segment(rows, files: &files)
      }
      let rest = rows.filter(\.unidentified)
      if rest.isEmpty {
        pass.segments[index].identified = true
      } else if rest.allSatisfy({ skipped.contains($0.id) }) {
        skipped.insert(pass.segments[index].name)
      }
      guard rows != saved || rest.isEmpty else { return .unchanged }
      state.history?[place] = pass
      state.identifyWindow(folder, validity: pass.uidValidity, from: rows)
      return .read(files)
    }
    // History can lack a row of the window when another took its place in the folder.
    guard
      let box = state.mailboxes.firstIndex(where: { $0.name.utf8.elementsEqual(folder.utf8) })
    else { return .unchanged }
    let cache = state.mailboxes[box].cache
    var rows = cache.messages
    guard
      try await identify(&rows, in: folder, validity: cache.uidValidity, skipping: &skipped)
    else { return .renumbered }
    guard rows != cache.messages else { return .unchanged }
    state.mailboxes[box].cache.messages = rows
    return .read([:])
  }

  /// Asks for the newest unidentified rows. One without an answer, as when its message left the
  /// folder, can still have a Message-ID. It is asked for alone from then on, so that no other
  /// message is read again with it. False if the server numbered the folder anew.
  private func identify(
    _ rows: inout [IMAPState.Message], in folder: String, validity: UInt32,
    skipping skipped: inout Set<String>
  ) async throws -> Bool {
    let unknown = rows.filter { $0.unidentified && !skipped.contains($0.id) }
    let unasked = unknown.filter { $0.nameless == nil }.map(\.uid)
    guard let last = unasked.max() ?? unknown.map(\.uid).max() else { return true }
    let first = unasked.min() ?? last
    let below = last == .max ? last : last + 1
    let data = try await transport.imap(
      .history(folder, above: first, below: below, known: []), session: nil)
    guard let page = try? JSONDecoder().decode(Page.self, from: data), page.below < below
    else { throw MailboxFailure.unavailable }
    guard page.uidValidity == validity else { return false }
    let answers = Dictionary(page.messages.map { ($0.uid, $0) }, uniquingKeysWith: { $1 })
    for index in rows.indices where rows[index].unidentified {
      if let answer = answers[rows[index].uid] {
        rows[index].messageID = answer.validMessageID
        rows[index].nameless = answer.validMessageID == nil ? true : nil
      } else if (max(first, page.below)..<below).contains(rows[index].uid) {
        rows[index].nameless = false
        skipped.insert(rows[index].id)
      }
    }
    return true
  }
}

extension IMAPState {
  var progress: (downloaded: Int, total: Int?, complete: Bool) {
    let listed = Set(folders.filter(\.selectable).map(\.name))
    let active = (history ?? []).filter { listed.contains($0.folder) }
    let started = !listed.isEmpty && active.count == listed.count
    let downloaded = active.flatMap(\.segments).reduce(0) { $0 + $1.count }
    let complete =
      started
      && active.allSatisfy {
        $0.complete == true && $0.below == $0.above && $0.checking == nil && $0.rereading == nil
      }
    return (downloaded, started ? active.reduce(0) { $0 + $1.total } : nil, complete)
  }
}
