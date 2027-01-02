import Foundation
import MailDomain

struct IMAPReader: Sendable {
  let transport: any IMAPTransport
  let segments = SegmentIndex()

  struct Session: Sendable {
    let transport: any IMAPTransport
    let id: IMAPSession.ID

    func read<T: Decodable>(_ request: IMAPRequest) async throws -> T {
      try Task.checkCancellation()
      let data = try await transport.imap(request, session: id)
      switch request {
      case .move, .copy, .mark, .expunge, .append: break
      default: try Task.checkCancellation()
      }
      guard let result = try? JSONDecoder().decode(T.self, from: data) else {
        throw MailboxFailure.unavailable
      }
      return result
    }

    func listing() async throws -> Listing {
      let raw: Listing.Response = try await read(.list)
      return try Listing(raw)
    }

    func capabilities() async throws -> Set<String> {
      struct Reply: Decodable { let capabilities: [String] }
      let reply: Reply = try await read(.capabilities)
      return Set(reply.capabilities.map { $0.uppercased() })
    }

    /// The copies of the message in the folder, of the 50 newest with its Message-ID. Another
    /// message can name the same one.
    func copies(of message: IMAPState.Message, in folder: String, at validity: UInt32? = nil)
      async throws -> [IMAPState.Message]
    {
      // A search opens the folder. It takes the ID without its angle brackets, and the vault refuses
      // some that are valid.
      guard let id = message.messageID?.dropFirst().dropLast(), id.count <= 300,
        id.wholeMatch(of: /[^\s<>"\\@]+@[^\s<>"\\@]+/) != nil
      else { return [] }
      let matches: Matches
      do {
        matches = try await read(.sent(folder, messageID: String(id), newest: 50))
      } catch IMAPFailure.rejected { return [] }
      try matches.validate(limit: 50)
      guard matches.uidValidity == validity ?? matches.uidValidity, !matches.uids.isEmpty
      else { return [] }
      let envelopes: Envelopes = try await read(.envelopes(matches.uids))
      return try IMAPState.rows(
        envelopes.messages, folder: folder, validity: matches.uidValidity, limit: 50
      ).filter(message.names)
    }
  }

  func session<T: Sendable>(
    isolation: isolated (any Actor)? = #isolation,
    _ work: (Session) async throws -> T
  ) async throws -> T {
    try Task.checkCancellation()
    let opened = try await transport.imap(.open, session: nil)
    guard let id = (try? JSONDecoder().decode(Opened.self, from: opened))?.session
    else { throw MailboxFailure.unavailable }
    do {
      let value = try await work(Session(transport: transport, id: id))
      await transport.closeIMAP(id)
      return value
    } catch {
      await transport.closeIMAP(id)
      throw error
    }
  }

  private struct Opened: Decodable { let session: IMAPSession.ID }
  struct Listing {
    struct Response: Decodable {
      struct Item: Decodable {
        let name: String
        let attributes: [String]
        let delimiter: String?
      }
      let folders: [Item]
      let skippable: [String]
    }

    let folders: [IMAPState.Folder]
    let skippable: [String]

    init(_ raw: Response) throws {
      skippable = raw.skippable.map(Self.fold)
      folders = raw.folders.map { item in
        let inbox = item.name.utf8.count == 5 && item.name.lowercased() == "inbox"
        let attributes = Set(item.attributes.map { $0.lowercased() })
        let roles = ["inbox", "archive", "drafts", "junk", "sent", "trash", "all", "flagged"].filter
        {
          ($0 == "inbox" && inbox) || attributes.contains("\\" + $0)
        }
        return .init(
          name: inbox ? "INBOX" : item.name, roles: roles,
          selectable: !attributes.contains("\\noselect"), delimiter: item.delimiter)
      }
      guard Set(folders.map(\.name)).count == folders.count,
        folders.allSatisfy({ !$0.name.isEmpty && $0.delimiter != "" })
      else { throw MailboxFailure.unavailable }
    }

    private static func fold(_ value: String) -> String {
      value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    // Both LIST wildcards can cover a skipped namespace. Overmatching and
    // exhaustion of the shared comparison budget must preserve local mail.
    func retains(_ name: String, budget: inout Int) -> Bool {
      if name == "INBOX" { return true }
      if let folder = folders.first(where: { $0.name.utf8.elementsEqual(name.utf8) }) {
        return folder.selectable
      }
      let text = Self.fold(name)
      return skippable.contains { pattern in
        budget -= (pattern.utf8.count + 1) * (text.utf8.count + 1)
        if budget < 0 { return true }
        let parts = pattern.components(separatedBy: CharacterSet(charactersIn: "*%"))
        guard parts.count > 1, let first = parts.first, let last = parts.last else {
          return text == pattern
        }
        guard text.hasPrefix(first), text.hasSuffix(last) else { return false }
        var rest = text.dropFirst(first.count)
        for part in parts.dropFirst().dropLast() where !part.isEmpty {
          guard let found = rest.range(of: part) else { return false }
          rest = rest[found.upperBound...]
        }
        return rest.hasSuffix(last)
      }
    }
  }

  struct Matches: Codable, Equatable {
    let uidValidity: UInt32
    let uids: [UInt32]
    let total: Int

    func validate(limit: Int) throws {
      guard uidValidity > 0, uids.count == min(total, limit), Set(uids).count == uids.count,
        !uids.contains(0)
      else { throw MailboxFailure.unavailable }
    }
  }

  struct Envelope: Decodable {
    let uid: UInt32
    let flags: [String]
    let received: Double
    let sent: Double?
    let sender, address, subject: String
    let recipients: [String]
    let messageId, inReplyTo: String?
    let references, contentTypes, listIds: [String]?
    let severalSenders: Bool?

    var validMessageID: String? { messageId.flatMap { isMessageID($0) ? $0 : nil } }
  }

  struct Flags: Decodable {
    struct Entry: Decodable { let uid: UInt32; let flags: [String] }
    let flags: [Entry]
  }

  struct Envelopes: Decodable { let messages: [Envelope] }
  struct Selection: Decodable {
    let uidValidity, uidNext: UInt32
    let messages: Int
  }

  // Without a folder, only the list of folders. A list that lacks the Inbox is not trusted.
  func synchronize(_ original: IMAPState, folder: String?, started: String)
    async throws -> (IMAPState, [InboxMessage], [UInt32: IMAPState.Revision])
  {
    try await session { session in
      let capabilities = try await session.capabilities()
      let listing = try await session.listing()
      let expected = folder ?? "INBOX"
      guard
        listing.folders.contains(where: {
          $0.selectable && $0.name.utf8.elementsEqual(expected.utf8)
        })
      else { throw MailboxFailure.unavailable }
      var state = original
      state.folders = listing.folders
      state.listsAll = listing.skippable.isEmpty
      state.capabilities = .init(
        moves: !capabilities.isDisjoint(with: ["MOVE", "UIDPLUS"]),
        idle: capabilities.contains("IDLE"), atomic: capabilities.contains("MOVE"))
      var budget = 1 << 24
      state.mailboxes.removeAll { !listing.retains($0.name, budget: &budget) }
      state.arrivals?.removeAll { !listing.retains($0.folder, budget: &budget) }
      let listed = Set(listing.folders.map { Data($0.name.utf8) })
      func lostRecipients(_ name: String) -> Bool {
        listed.contains(Data(name.utf8)) && original.folders.retainsRecipients(in: name)
          && !listing.folders.retainsRecipients(in: name)
      }
      state.history?.removeAll {
        !listing.retains($0.folder, budget: &budget) || lostRecipients($0.folder)
      }
      for i in state.mailboxes.indices where lostRecipients(state.mailboxes[i].name) {
        for j in state.mailboxes[i].cache.messages.indices {
          state.mailboxes[i].cache.messages[j].recipients = nil
          state.mailboxes[i].cache.messages[j].sentAt = nil
        }
      }
      guard let folder else { return (state, [], [:]) }
      let selected: Selection = try await session.read(.examine(folder))
      guard selected.uidValidity > 0, selected.messages >= 0 else {
        throw MailboxFailure.unavailable
      }
      let count = min(selected.messages, 200)
      let previous = state.cache(folder)
      let sent = listing.folders.retainsRecipients(in: folder)
      var merged = [UInt32: IMAPState.Message]()
      var observed = [UInt32: IMAPState.Message]()
      // Those of these that the folder still has, with their flags.
      func present(_ rows: [IMAPState.Message]) async throws -> [UInt32: IMAPState.Message] {
        var found = [UInt32: IMAPState.Message]()
        let known = Dictionary(uniqueKeysWithValues: rows.map { ($0.uid, $0) })
        // The vault takes 200 at a time.
        for start in stride(from: 0, to: count > 0 ? rows.count : 0, by: 200) {
          let flags: Flags = try await session.read(
            .flags(rows[start...].prefix(200).map(\.uid)))
          for result in flags.flags {
            guard var row = known[result.uid] else { continue }
            let flags = Set(result.flags.map { $0.lowercased() })
            row.unread = !flags.contains("\\seen")
            row.flagged = flags.contains("\\flagged")
            row.draft = flags.contains("\\draft") ? true : nil
            found[row.uid] = row
          }
        }
        return found
      }
      if let previous, previous.uidValidity == selected.uidValidity {
        // Only a missing UID in the flag read proves departure. Falling outside
        // the latest 200 messages must never remove a downloaded row.
        observed = try await present(previous.messages)
        if let start = UInt32(exactly: previous.uidNext), start > 0,
          previous.messages.allSatisfy({ ($0.recipients != nil) == sent }),
          selected.uidNext >= start, selected.uidNext - start <= 200, count > 0
        {
          merged = observed
          if selected.uidNext > start {
            let arrivals: Envelopes = try await session.read(.from(start))
            for row in try IMAPState.rows(
              arrivals.messages, folder: folder, validity: selected.uidValidity, limit: 200,
              sent: sent)
            where row.uid >= previous.uidNext { merged[row.uid] = row }
          }
        }
      }
      // Mail that kept its UID when it moved here can be below the last UIDNEXT. This device moved it,
      // or the folder holds more than was saved of it.
      let arrived = Set(
        state.arrivals?.lazy.filter { $0.folder.utf8.elementsEqual(folder.utf8) }
          .compactMap { $0.uid(at: selected.uidValidity) } ?? [])
      // The server need not say which UID it gave a message that moved here.
      let unnamed = (state.arrivals ?? []).filter {
        $0.folder.utf8.elementsEqual(folder.utf8) && $0.uid(at: selected.uidValidity) == nil
      }
      let missing =
        !unnamed.isEmpty || !arrived.isSubset(of: merged.keys)
        || state.pass(folder).map { pass in
          pass.complete == true
            && pass.saved + (pass.unlisted ?? 0) + merged.keys.count { $0 >= pass.top }
              < selected.messages
        } == true
      if merged.count < count || count > 0 && missing {
        let newest: Envelopes = try await session.read(
          .newest(count: count, total: selected.messages))
        for row in try IMAPState.rows(
          newest.messages, folder: folder, validity: selected.uidValidity, limit: count, sent: sent)
        {
          merged[row.uid] = row
        }
      }
      var changes = [UInt32: IMAPState.Revision]()
      var departures = [IMAPState.Message]()
      if let previous, previous.uidValidity == selected.uidValidity {
        for old in previous.messages {
          guard let row = merged[old.uid] ?? observed[old.uid] else {
            departures.append(old)
            changes[old.uid] = .departed; continue
          }
          if row.draft != old.draft || row.unread != old.unread || row.flagged != old.flagged {
            changes[old.uid] = .flags(of: row)
          }
        }
      }
      // Nothing compared the other rows with history: those that are back in the window, and all
      // after an older app or an evicted window.
      let compared = Set(previous?.flagsRead == true ? previous?.messages.map(\.id) ?? [] : [])
      for row in observed.merging(merged, uniquingKeysWith: { $1 }).values
      where !compared.contains(row.id) { changes[row.uid] = .flags(of: row) }
      let messages = merged.values.sorted { $0.uid > $1.uid }.prefix(200).sorted {
        $0.receivedAt > $1.receivedAt
      }
      state.mailboxes.removeAll { $0.name.utf8.elementsEqual(folder.utf8) }
      state.history?.removeAll {
        $0.folder.utf8.elementsEqual(folder.utf8) && $0.uidValidity != selected.uidValidity
      }
      let prior =
        previous.flatMap { $0.uidValidity == selected.uidValidity ? $0.uidNext : nil } ?? 0
      let next = max(prior, UInt64(selected.uidNext), merged.keys.max().map { UInt64($0) + 1 } ?? 0)
      let whole = messages.filter { $0.uid < selected.uidNext }.count >= selected.messages
      let priorTime = previous.flatMap {
        $0.uidValidity == selected.uidValidity ? $0.synchronizedAt : nil
      }
      var cache = IMAPState.Cache(
        uidValidity: selected.uidValidity, uidNext: next,
        messages: messages, whole: whole ? true : nil,
        synchronizedAt: max(started, priorTime ?? started))
      cache.flagsRead = true
      state.returned(messages)
      if folder == "INBOX", let previous, previous.uidValidity == selected.uidValidity {
        // No window lists what was kept for Snoozed, and history can be still to come.
        let leaving = Set((state.leavingMail ?? []).map(\.id))
        let aside =
          ((state.snoozedMail ?? []).filter { !leaving.contains($0.id) } + (state.leavingMail ?? []))
          .filter { $0.uidValidity == selected.uidValidity }
        let kept = try await present(aside.filter { merged[$0.uid] == nil })
        cache.departures = previous.departures
        cache.remember(
          departures + aside.filter { merged[$0.uid] == nil && kept[$0.uid] == nil })
        cache.departures?.removeAll { merged[$0.uid] != nil }
        // History can have the same messages, and each change makes it read all of them.
        for old in aside where merged[old.uid] == nil {
          guard let row = kept[old.uid] else { changes[old.uid] = .departed; continue }
          if row != old { changes[old.uid] = .flags(of: row) }
        }
        let listed = Set(messages.map(\.uid))
        state.leavingMail = kept.values.filter { leaving.contains($0.id) }
        state.snoozedMail =
          kept.values.filter { !leaving.contains($0.id) }
          + previous.messages.compactMap { merged[$0.uid] ?? observed[$0.uid] }
          .filter { !listed.contains($0.uid) }
      }
      for arrival in unnamed {
        let rows = messages.filter(arrival.message.names)
        state.name(
          arrival,
          as: rows.isEmpty && !whole
            ? try await session.copies(
              of: arrival.message, in: folder, at: selected.uidValidity) : rows)
      }
      // An arrival stays until history has read it, as newer mail can push it out of the window.
      let window = Set(messages.map(\.uid))
      let outside = (state.arrivals ?? []).filter { $0.folder.utf8.elementsEqual(folder.utf8) }
        .compactMap(\.moved).filter { !window.contains($0.uid) }
      let found = try await present(outside)
      let gone = Set(outside.filter { found[$0.uid] == nil }.map(\.id))
      state.arrivals?.removeAll { $0.id.map(gone.contains) == true }
      // History can list the same messages since before they left the folder and came back.
      for row in outside { changes[row.uid] = found[row.uid].map { .flags(of: $0) } ?? .departed }
      // Another client can have changed them meanwhile.
      let current = Dictionary(
        uniqueKeysWithValues: (messages + found.values).map { ($0.id, $0) })
      state.arrivals = state.arrivals?.map { arrival in
        guard let row = arrival.id.flatMap({ current[$0] }) else { return arrival }
        var arrival = arrival
        (arrival.message.unread, arrival.message.flagged, arrival.message.draft) =
          (row.unread, row.flagged, row.draft)
        return arrival
      }
      // The window can be evicted before history has downloaded what it lists.
      for i in (state.history ?? []).indices
      where state.history?[i].folder.utf8.elementsEqual(folder.utf8) == true {
        state.history?[i].next = UInt32(clamping: next)
      }
      state.mailboxes.insert(
        .init(name: folder, cache: cache),
        at: folder == "INBOX" || state.mailboxes.first?.name != "INBOX" ? 0 : 1)
      guard folder == "INBOX", let previous, previous.uidValidity == cache.uidValidity,
        previous.uidNext > 0, let since = previous.synchronizedAt
      else { return (state, [], changes) }
      guard let last = try? Date.ISO8601FormatStyle().parse(since) else {
        return (state, [], changes)
      }
      let cutoff = last.addingTimeInterval(-300).ISO8601Format(
        .init(includingFractionalSeconds: true))
      let arrivals = messages.filter {
        $0.unread && $0.uid >= previous.uidNext && $0.receivedAt >= cutoff
      }
      return (state, arrivals.map(\.row), changes)
    }
  }

  private struct Query {
    var words = [String]()
    var fields = [(key: String, value: String)]()
    var attachment = false

    init(_ text: String) {
      for word in text.split(whereSeparator: \.isWhitespace) {
        let parts = word.split(separator: ":", maxSplits: 1)
        if parts.count == 2 {
          let key = parts[0].lowercased(), value = String(parts[1])
          if key == "from" { fields.append((key, value)); continue }
          if key == "has", value.lowercased() == "attachment" { attachment = true; continue }
          if key == "after" || key == "before" {
            let day = value.replacing("/", with: "-")
            let format = Date.ISO8601FormatStyle().year().month().day()
            if let year = Int(day.prefix(4)), (1900...2500).contains(year),
              let date = try? format.parse(day), format.format(date) == day
            {
              fields.append((key == "after" ? "since" : key, day))
              continue
            }
          }
        }
        words.append(String(word))
      }
    }
  }

  /// The matches of one folder that a search has still to read.
  struct Unread: Sendable {
    let folder: String
    // Where the last page ended. Nil for a folder that no page has reached.
    var end: (validity: UInt32, uid: UInt32)?
  }

  /// The newest 50 matches in each of up to 50 folders, or of those `page` names. `skipped` says
  /// that the server no longer selects one of them.
  func search(_ text: String, page: [Unread]?) async throws -> (
    rows: [IMAPState.Message], next: [Unread], skipped: Bool, folders: [IMAPState.Folder]
  ) {
    guard !text.isEmpty, text.count <= 200, text.rangeOfCharacter(from: .controlCharacters) == nil
    else { throw MailboxFailure.invalidated }
    let query = Query(text)
    let remainder = query.words.joined(separator: " ")
    guard query.attachment || !query.fields.isEmpty || !remainder.isEmpty else {
      throw MailboxFailure.invalidated
    }
    return try await session { session in
      let live = try await session.listing().folders
      let kept = live.resolving(transport.imapChoices)
        .filter { Set($0.roles).isDisjoint(with: ["junk", "trash"]) }
      let searched = kept.filter(\.selectable)
        .sorted { $0.priority < $1.priority }.map { Unread(folder: $0.name) }
      // A folder can become Junk or Trash between two pages, or stop being selectable.
      let left = Set(live.map(\.name)).subtracting(searched.map(\.folder))
      let folders = page?.filter { !left.contains($0.folder) } ?? searched
      var rows = [IMAPState.Message]()
      var next = Array(folders.dropFirst(50))
      let closed = Set(kept.lazy.filter { !$0.selectable }.map(\.name))
      var skipped = page?.contains { closed.contains($0.folder) } ?? false
      for unread in folders.prefix(50) {
        let folder = unread.folder, end = unread.end
        let page: Matches
        do {
          page = try await session.read(
            .search(folder, text: remainder, fields: query.fields, below: end?.uid))
        } catch IMAPFailure.missingFolder { skipped = true; continue }
        try page.validate(limit: 50)
        // A renumbered folder has lost its place, so only a new search can list it.
        if let end {
          guard end.validity == page.uidValidity, page.uids.allSatisfy({ $0 < end.uid }) else {
            throw MailboxFailure.unavailable
          }
        }
        guard let last = page.uids.min() else { continue }
        if page.total > page.uids.count {
          next.append(Unread(folder: folder, end: (page.uidValidity, last)))
        }
        let envelopes: Envelopes = try await session.read(.envelopes(page.uids))
        guard envelopes.messages.allSatisfy({ page.uids.contains($0.uid) }) else {
          throw MailboxFailure.unavailable
        }
        let matches = try IMAPState.rows(
          envelopes.messages, folder: folder, validity: page.uidValidity,
          limit: 50, sent: live.retainsRecipients(in: folder))
        rows += matches.filter { !query.attachment || $0.attachment == true }
      }
      return (rows.sorted { $0.receivedAt > $1.receivedAt }, next, skipped, live)
    }
  }

  /// The message with this ID, while its folder still holds it under the same UID.
  func message(_ id: String) async throws -> (
    row: IMAPState.Message, folders: [IMAPState.Folder]
  )? {
    guard let place = IMAPState.place(of: id) else { return nil }
    return try await session { session in
      let folders = try await session.listing().folders
      guard folders.contains(where: { $0.name == place.folder && $0.selectable }) else {
        return nil
      }
      let selected: Selection = try await session.read(.examine(place.folder))
      guard selected.uidValidity == place.validity else { return nil }
      let page: Envelopes = try await session.read(.envelopes([place.uid]))
      return try IMAPState.rows(
        page.messages.filter { $0.uid == place.uid }, folder: place.folder,
        validity: place.validity, limit: 1, sent: folders.retainsRecipients(in: place.folder)
      ).first.map { ($0, folders) }
    }
  }

  func wait(seconds: Int) async throws -> Bool {
    try await session { session in
      let end = ContinuousClock.now.advanced(by: .seconds(seconds))
      while ContinuousClock.now < end {
        let remaining = ContinuousClock.now.duration(to: end).components.seconds
        let reply: Events = try await session.read(
          .idle("INBOX", seconds: min(seconds, Int(remaining) + 1)))
        if !Set(reply.events).isDisjoint(with: ["exists", "expunge", "vanished", "fetch"]) {
          return true
        }
        if reply.events.contains("bye") { throw MailboxFailure.unavailable }
        if reply.events.isEmpty { return false }
      }
      return false
    }
  }

  private struct Events: Decodable { let events: [String] }
}
