import Foundation
import Synchronization

#if canImport(SwiftMail)
  import SwiftMail
#endif

// A folder as the server lists it: its LIST attributes, such as `\Sent` or `\Noselect`, and its
// hierarchy delimiter, such as `/`, which nests one folder name under another.
struct ImapListedFolder: Sendable, Equatable {
  let name: String
  let attributes: [String]
  let delimiter: String?
}

// Every folder the server lists. SwiftMail skips a LIST of another user's or a shared namespace
// that the server refuses and merges the rest without saying which it skipped; `skippable` holds
// those LIST patterns, a namespace root or a prefix ending in `*`, whose folders may be missing.
struct ImapListing: Sendable, Equatable {
  let folders: [ImapListedFolder]
  var skippable: [String] = []
}

// What a folder search looks for: a short text anywhere in the message, unless empty, and each of
// a query's fields; or the Message-ID header of a message Unwired sent, which marks its Sent copy.
// Some servers, such as Seznam Email's, drop the connection on a Content-Type search.
enum ImapSearchCriterion: Sendable, Equatable {
  case text(String, fields: [ImapSearchField] = [])
  case messageId(String)
}

// A search query's field as IMAP's own search key: FROM, or SINCE and BEFORE a day received.
enum ImapSearchField: Sendable, Equatable {
  case from(String)
  case since(Date)
  case before(Date)

  // The days are UTC midnights, which a UTC calendar reads back as the same day.
  static let calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
  }()

  // A field TypeScript names: `from` with its text, or `since` or `before` with a `YYYY-MM-DD` day
  // that exists and IMAP can write.
  init?(field: String, value: String) {
    switch field {
    case "from": self = .from(value)
    case "since", "before":
      guard let match = value.wholeMatch(of: /(\d{4})-(\d{2})-(\d{2})/) else { return nil }
      let (year, month, date) = (Int(match.1), Int(match.2), Int(match.3))
      // IMAP dates hold the years 1900 to 2500 only; SwiftMail traps on any other.
      guard let year, (1900...2500).contains(year),
        let day = Self.calendar.date(from: DateComponents(year: year, month: month, day: date))
      else { return nil }
      let read = Self.calendar.dateComponents([.year, .month, .day], from: day)
      guard read.year == year, read.month == month, read.day == date else { return nil }
      self = field == "since" ? .since(day) : .before(day)
    default: return nil
    }
  }
}

// One authenticated session that TypeScript drives through purpose-named primitives. Closing it
// ends the connection, failing any command still in flight.
protocol ImapSession: Sendable {
  func capabilities() async throws -> [String]
  // Every folder the server lists, in every namespace it declares.
  func folders() async throws -> ImapListing
  // Selects the folder read-write for the commands that follow and returns its UIDVALIDITY; refuses
  // a folder the server does not select, one without UIDVALIDITY and a read-only selection.
  func select(_ folder: String) async throws -> UInt32
  // Each change sends one command for one message of the selected folder. Once sent, a failure
  // other than the server's refusal is `interrupted`: the server may have applied it.
  func store(_ uid: UInt32, flag: ImapStoredFlag, set: Bool) async throws
  // MOVE, with where COPYUID says the message went when the server reports it.
  func move(_ uid: UInt32, to destination: String) async throws -> ImapCopy?
  // COPY, with the COPYUID receipt when the server reports one.
  func copy(_ uid: UInt32, to destination: String) async throws -> ImapCopy?
  // UID EXPUNGE of this message alone; a plain EXPUNGE would remove other clients' deleted mail.
  func expunge(_ uid: UInt32) async throws
  // Waits in IDLE on the folder until the server sends an event or `seconds` pass, and reports the
  // kinds of event sent before the wait ended, none when the folder stayed quiet: `exists`,
  // `expunge`, `vanished`, `recent`, `flags`, `fetch`, `alert`, `capability` or `bye`.
  func idle(folder: String, seconds: Int) async throws -> [String]
  // Examines the folder read-only for the reads that follow; refuses one without UIDVALIDITY.
  func examine(_ folder: String) async throws -> ImapSelection
  // Envelopes of the examined folder's messages that `read` names.
  func envelopes(_ read: ImapEnvelopeRead) async throws -> [ImapEnvelope]
  // The flags of each named message still in the selected or examined folder.
  func flags(_ uids: [UInt32]) async throws -> [UInt32: [String]]
  // Examines the folder and searches it; refuses a folder the server no longer selects, one
  // without UIDVALIDITY, and a text in a charset the server cannot search.
  func search(_ folder: String, for criterion: ImapSearchCriterion, newest: Int, below: UInt32?)
    async throws -> ImapMatches
  // Appends the message to the folder byte for byte, with the flags and received date given, and
  // returns where APPENDUID says it went when the server reports it. Once sent, a failure other than
  // the server's refusal leaves it uncertain whether the message arrived.
  func append(_ folder: String, message: Data, flags: [ImapStoredFlag], date: Date?) async throws
    -> ImapCopy?
  func close() async
}

extension ImapSession {
  func search(_ folder: String, for criterion: ImapSearchCriterion, newest: Int) async throws
    -> ImapMatches
  {
    try await search(folder, for: criterion, newest: newest, below: nil)
  }
}

// The flags a change stores: read state, the star, and deletion before a targeted expunge.
enum ImapStoredFlag: String, Sendable {
  case seen
  case flagged
  case deleted
}

#if canImport(SwiftMail)
  final class SwiftMailImapSession: ImapSession {
    // The LIST attributes SwiftMail reports, by their RFC 3501, 6154 and 8457 names.
    private static let attributes: [(Mailbox.Info.Attributes, String)] = [
      (.noSelect, "\\Noselect"), (.hasChildren, "\\HasChildren"),
      (.hasNoChildren, "\\HasNoChildren"),
      (.marked, "\\Marked"), (.unmarked, "\\Unmarked"), (.archive, "\\Archive"),
      (.drafts, "\\Drafts"), (.flagged, "\\Flagged"), (.junk, "\\Junk"), (.sent, "\\Sent"),
      (.trash, "\\Trash"), (.inbox, "\\Inbox"), (.all, "\\All"), (.important, "\\Important"),
    ]
    private let server: IMAPServer
    // The folder the last EXAMINE opened and its UIDVALIDITY, which an envelope read examines again
    // after SwiftMail drops its connection.
    private let examined = Mutex<(folder: String, uidValidity: UInt32)?>(nil)

    init(server: IMAPServer) { self.server = server }

    private func examine(_ server: IMAPServer, _ folder: String) async throws -> Mailbox.Selection {
      examined.withLock { $0 = nil }
      let selection = try await SwiftMailImap.examine(server, folder: folder)
      examined.withLock { $0 = (folder, selection.uidValidity.value) }
      return selection
    }

    private func run<Value: Sendable>(_ work: @Sendable (IMAPServer) async throws -> Value)
      async throws -> Value
    {
      do { return try await work(server) } catch { throw SwiftMailImap.failure(error) }
    }

    func capabilities() async throws -> [String] {
      try await run { try await $0.fetchCapabilities().map { String($0) } }
    }

    func folders() async throws -> ImapListing {
      try await run { server in
        // SwiftMail ignores namespace discovery failures at login; retirement needs the full list.
        if await server.namespaces == nil {
          let capabilities = try await server.fetchCapabilities()
          if capabilities.contains(where: { String($0) == "NAMESPACE" }) {
            _ = try await server.fetchNamespaces()
          }
        }
        // SwiftMail lists by the namespaces it holds when listing starts, and a re-login between its
        // LIST commands may replace them; the patterns it may have skipped come from that snapshot.
        let namespaces = await server.namespaces
        let listed: [Mailbox.Info]
        do {
          listed = try await server.listMailboxes()
        } catch is ExceededListResponseLimitError {
          throw RegistrationError.unavailable
        }
        // SwiftMail's reconnect inside a command logs in again without updating
        // `server.namespaces`, so the session that ended the listing is asked for its own.
        let ended =
          namespaces == nil ? await server.namespaces : try await server.fetchNamespaces()
        guard ended?.listingPatterns(for: "*") == namespaces?.listingPatterns(for: "*") else {
          throw RegistrationError.unavailable
        }
        let skippable: Set<String> =
          namespaces.map { namespaces in
            let personal = NamespaceResponse(
              personal: namespaces.personal, otherUsers: [], shared: [])
            return Set(namespaces.listingPatterns(for: "*"))
              .subtracting(personal.listingPatterns(for: "*"))
          } ?? Set()
        return ImapListing(
          folders: listed.map { info in
            ImapListedFolder(
              name: info.name,
              attributes: Self.attributes.filter { info.attributes.contains($0.0) }.map(\.1),
              delimiter: info.hierarchyDelimiter)
          },
          skippable: skippable.sorted())
      }
    }

    func select(_ folder: String) async throws -> UInt32 {
      try await run { server in
        examined.withLock { $0 = nil }
        let selection: Mailbox.Selection
        do {
          selection = try await server.selectMailbox(folder)
        } catch IMAPError.selectFailed {
          throw ImapFailure.missing
        }
        // SwiftMail defaults to zero when SELECT omits UIDVALIDITY. No UID is safe to change then.
        guard selection.uidValidity.value > 0 else { throw ImapFailure.changed }
        guard !selection.isReadOnly else { throw ImapFailure.unsupported }
        return selection.uidValidity.value
      }
    }

    func examine(_ folder: String) async throws -> ImapSelection {
      try await run { server in
        let selection = try await examine(server, folder)
        return ImapSelection(
          uidValidity: selection.uidValidity.value, uidNext: selection.uidNext.value,
          messages: selection.messageCount)
      }
    }

    func envelopes(_ read: ImapEnvelopeRead) async throws -> [ImapEnvelope] {
      try await run { server in
        let named: [UInt32]? = if case .uids(let uids) = read { uids } else { nil }
        return try await SwiftMailImap.envelopes(
          server, examined: examined.withLock { $0 }, uids: named
        ) { fields, limits in
          switch read {
          case .uids(let uids):
            let named = UIDSet(uids.map(UID.init))
            return try await server.fetchMessageInfosBulk(
              using: named, options: .slim, headerFields: fields, limits: limits(named.count))
          case .from(let uid):
            // Names no count of messages, so 200 replies are its limit, unsolicited ones included.
            let most = FetchReceiveLimits(
              maximumReplies: 200, maximumPayloadBytes: limits(200).maximumPayloadBytes)
            return try await server.fetchMessageInfos(
              uidRange: UID(uid)..., options: .slim, headerFields: fields, limits: most)
          case .newest(let count, let total):
            let named = SequenceNumber(max(1, total - count + 1))...SequenceNumber(total)
            let newest = try await server.fetchMessageInfos(
              sequenceRange: named, options: .slim, headerFields: fields,
              limits: limits(min(count, total))
            ).filter { named.contains($0.sequenceNumber) }
            // A server cannot renumber messages during this read (RFC 3501, 7.4.1), so a flag change
            // without a UID is for the message that has its number.
            return newest.map { info in
              var info = info
              info.uid =
                info.uid
                ?? newest.first { $0.sequenceNumber == info.sequenceNumber && $0.uid != nil }?.uid
              return info
            }
          }
        }
      }
    }

    func flags(_ uids: [UInt32]) async throws -> [UInt32: [String]] {
      try await run { server in
        let named = UIDSet(uids.map(UID.init))
        let present = try await server.fetchMessageInfosBulk(
          using: named, options: .uidFlagsOnly, limits: SwiftMailImap.limits(named.count))
        var flags: [UInt32: [String]] = [:]
        for info in present {
          if let uid = info.uid?.value, uids.contains(uid) {
            flags[uid] = info.flags.map(SwiftMailImap.flag)
          }
        }
        return flags
      }
    }

    func store(_ uid: UInt32, flag: ImapStoredFlag, set: Bool) async throws {
      let stored: Flag =
        switch flag {
        case .seen: .seen
        case .flagged: .flagged
        case .deleted: .deleted
        }
      try await change {
        try await $0.store(flags: [stored], on: UIDSet(UID(uid)), operation: set ? .add : .remove)
      }
    }

    func move(_ uid: UInt32, to destination: String) async throws -> ImapCopy? {
      Self.receipt(
        try await change {
          try await $0.move(messages: UIDSet(UID(uid)), to: destination, fallback: .disabled)
        }, uid)
    }

    func copy(_ uid: UInt32, to destination: String) async throws -> ImapCopy? {
      Self.receipt(
        try await change { try await $0.copy(messages: UIDSet(UID(uid)), to: destination) }, uid)
    }

    func expunge(_ uid: UInt32) async throws {
      try await change { try await $0.expunge(messages: UIDSet(UID(uid))) }
    }

    // Runs one change command. Partial completion is uncertain; a definite refusal does not
    // authorize another attempt.
    private func change<Value: Sendable>(_ work: @Sendable (IMAPServer) async throws -> Value)
      async throws -> Value
    {
      do {
        return try await work(server)
      } catch let error as IMAPError {
        switch error {
        case .moveFailedAfterPossiblePartialCompletion, .moveFailedAfterPartialCompletion,
          .moveFallbackFailedAfterCopy:
          throw ImapFailure.interrupted
        case .storeFailed, .copyFailed, .moveFailed, .expungeFailed, .commandFailed:
          throw ImapFailure.rejected
        // SwiftMail refuses before sending when the server lacks MOVE or UIDPLUS.
        case .commandNotSupported: throw ImapFailure.unsupported
        default: throw ImapFailure.interrupted
        }
      } catch let error as CancellationError {
        throw error
      } catch {
        throw ImapFailure.interrupted
      }
    }

    // Where COPYUID says the message went, when the server reported it.
    private static func receipt(_ copied: CopyUID?, _ uid: UInt32) -> ImapCopy? {
      guard let copied, copied.destinationUIDValidity.value > 0,
        let mapped = copied.mapping.first(where: { $0.source.value == uid }),
        mapped.destination.value > 0
      else { return nil }
      return ImapCopy(
        uidValidity: copied.destinationUIDValidity.value, uid: mapped.destination.value)
    }

    func search(
      _ folder: String, for criterion: ImapSearchCriterion, newest: Int, below: UInt32?
    ) async throws -> ImapMatches {
      let search: [SearchCriteria] =
        switch criterion {
        case .text(let text, let fields):
          (text.isEmpty ? [] : [.text(text)])
            + fields.map {
              switch $0 {
              case .from(let from): .from(from)
              case .since(let day): .since(day)
              case .before(let day): .before(day)
              }
            }
        // Bracketed, since iCloud Mail matches only the whole value, and a longer ID cannot hold it.
        case .messageId(let messageId): [.header("Message-ID", "<\(messageId)>")]
        }
      return try await run { server in
        let selection: Mailbox.Selection
        do {
          selection = try await examine(server, folder)
        } catch IMAPError.selectFailed {
          throw ImapFailure.missing
        }
        let matches: UIDSet
        do {
          // A query of fields the server cannot search, such as has:attachment alone, reads every
          // message.
          matches =
            try await server.extendedSearch(
              criteria: search.isEmpty ? [.all] : search, calendar: ImapSearchField.calendar
            ).all ?? UIDSet()
        } catch IMAPError.searchCharsetNotSupported {
          throw ImapFailure.unsupported
        }
        // The newest, without expanding ranges an untrusted server may report billions wide.
        let end = below.map { Int($0) - 1 } ?? .max
        let ranges = matches.ranges.filter { $0.lowerBound <= end }.map {
          $0.lowerBound...min($0.upperBound, end)
        }
        let uids = ranges.reversed().lazy.flatMap { $0.reversed() }.prefix(newest)
          .map { UInt32($0) }
        return ImapMatches(
          uidValidity: selection.uidValidity.value, uids: Array(uids),
          total: ranges.reduce(0) { $0 + $1.count })
      }
    }

    func append(_ folder: String, message: Data, flags: [ImapStoredFlag], date: Date?)
      async throws -> ImapCopy?
    {
      let stored = flags.map { flag -> Flag in
        switch flag {
        case .seen: .seen
        case .flagged: .flagged
        case .deleted: .deleted
        }
      }
      // A tagged NO or a message over the server's APPENDLIMIT is a refusal: nothing arrived.
      let result = try await change { server in
        do {
          return try await server.append(
            rawMessage: message, to: folder, flags: stored, internalDate: date)
        } catch IMAPError.appendLimitExceeded {
          throw IMAPError.commandFailed("APPENDLIMIT")
        }
      }
      guard let validity = result.uidValidity?.value, validity > 0, result.uids.count == 1,
        let uid = result.firstUID?.value, uid > 0
      else { return nil }
      return ImapCopy(uidValidity: validity, uid: uid)
    }

    func idle(folder: String, seconds: Int) async throws -> [String] {
      try await run { server in
        _ = try await examine(server, folder)
        let events = try await server.idle()
        let deadline = ContinuousClock.now + .seconds(seconds)
        // DONE ends the stream once the server acknowledges it, after any events it sent first.
        // The bound or the first event, whichever comes first, sends the only DONE, which runs to
        // its end: cancelling it would close the connection before the events that follow.
        let (start, starting) = AsyncStream<Void>.makeStream()
        let ending = Task {
          var waiting = start.makeAsyncIterator()
          guard await waiting.next() != nil else { return }
          try? await server.done()
        }
        let bound = Task {
          try await Task.sleep(until: deadline)
          starting.yield()
        }
        defer {
          bound.cancel()
          starting.finish()
        }
        var kinds: [String] = []
        for await event in events {
          let kind = Self.kind(event)
          guard !kinds.contains(kind) else { continue }
          kinds.append(kind)
          if kinds.count == 1 { starting.yield() }
        }
        starting.finish()
        await ending.value
        // A stream that ends quietly before its bound lost the connection.
        if kinds.isEmpty, ContinuousClock.now < deadline { throw ImapFailure.offline }
        return kinds
      }
    }

    private static func kind(_ event: IMAPServerEvent) -> String {
      switch event {
      case .exists: "exists"
      case .expunge: "expunge"
      case .vanished: "vanished"
      case .recent: "recent"
      case .flags: "flags"
      case .fetch, .fetchUID: "fetch"
      case .alert: "alert"
      case .capability: "capability"
      case .bye: "bye"
      }
    }

    // Closes without LOGOUT, which would wait behind a command still in flight.
    func close() async { try? await server.disconnect() }
  }
#endif

extension RegistrationStore {
  // Opens a session for a verified connection at the generation the caller opened. TypeScript runs
  // one operation in it and closes it; it also closes when the generation changes, when it stays
  // unused or open too long, and only a few may be open per connection.
  func imapOpen(connection: String, address: String, generation: String) async throws
    -> [String: Any]
  {
    closeStaleImapSessions()
    func full() -> Bool {
      imapHandles.values.filter { $0.connection == connection }.count
        >= imapSessionLimits.perConnection
    }
    // A full connection logs in no further. The registration gate serializes opens from
    // TypeScript; the check after login covers concurrent callers outside it.
    guard !full() else { throw RegistrationError.unavailable }
    var opened: (any ImapSession)?
    do {
      try await imapWork(connection: connection, address: address, generation: generation) {
        opened = try await imap.open($0, password: $1)
      }
      guard let session = opened, !full() else { throw RegistrationError.unavailable }
      let id = UUID().uuidString
      imapHandles[id] = ImapHandle(
        connection: connection, address: address, generation: mailboxGeneration(connection),
        subject: try imapConnection(connection).2.receipt.subject, session: session)
      scheduleImapSweep()
      return ["session": id]
    } catch {
      await opened?.close()
      throw error
    }
  }

  func imapCapabilities(connection: String, address: String, generation: String, session: String)
    async throws -> [String: Any]
  {
    let capabilities = try await imapCommand(
      session, connection: connection, address: address, generation: generation
    ) { try await $0.capabilities() }
    return ["capabilities": capabilities]
  }

  func imapListFolders(connection: String, address: String, generation: String, session: String)
    async throws -> [String: Any]
  {
    let listing = try await imapCommand(
      session, connection: connection, address: address, generation: generation
    ) { try await $0.folders() }
    return [
      "folders": listing.folders.map {
        var folder: [String: Any] = ["name": $0.name, "attributes": $0.attributes]
        folder["delimiter"] = $0.delimiter
        return folder
      },
      "skippable": listing.skippable,
    ]
  }

  func imapSelect(
    connection: String, address: String, generation: String, session: String, folder: String
  ) async throws -> [String: Any] {
    guard Self.imapFolderName(folder) else { throw RegistrationError.unavailable }
    let uidValidity = try await imapCommand(
      session, connection: connection, address: address, generation: generation
    ) { try await $0.select(folder) }
    return ["uidValidity": Double(uidValidity)]
  }

  // Waits in IDLE on the folder for up to `seconds`; resolves the kinds of event the server sent.
  func imapIdle(
    connection: String, address: String, generation: String, session: String, folder: String,
    seconds: Int
  ) async throws -> [String: Any] {
    guard Self.imapFolderName(folder), (1...600).contains(seconds) else {
      throw RegistrationError.unavailable
    }
    let events = try await imapCommand(
      session, connection: connection, address: address, generation: generation
    ) { try await $0.idle(folder: folder, seconds: seconds) }
    return ["events": events]
  }

  func imapExamine(
    connection: String, address: String, generation: String, session: String, folder: String
  ) async throws -> [String: Any] {
    guard Self.imapFolderName(folder) else { throw RegistrationError.unavailable }
    let selection = try await imapCommand(
      session, connection: connection, address: address, generation: generation
    ) { try await $0.examine(folder) }
    return [
      "uidValidity": Double(selection.uidValidity), "uidNext": Double(selection.uidNext),
      "messages": Double(selection.messages),
    ]
  }

  // At most 200 named, newest or arrived messages: a `UID n:*` read naming more fails as too large.
  func imapEnvelopes(
    connection: String, address: String, generation: String, session: String,
    read: ImapEnvelopeRead
  ) async throws -> [String: Any] {
    let bounded =
      switch read {
      case .uids(let uids): Self.imapUids(uids)
      case .from(let uid): uid > 0
      case .newest(let count, let total): (1...200).contains(count) && total > 0
      }
    guard bounded else { throw RegistrationError.unavailable }
    let envelopes = try await imapCommand(
      session, connection: connection, address: address, generation: generation
    ) { try await $0.envelopes(read) }
    return ["messages": envelopes.map(Self.envelopeReply)]
  }

  // The flags of at most 200 named messages; a message no longer in the folder is left out.
  func imapFlags(
    connection: String, address: String, generation: String, session: String, uids: [UInt32]
  ) async throws -> [String: Any] {
    guard Self.imapUids(uids) else { throw RegistrationError.unavailable }
    let flags = try await imapCommand(
      session, connection: connection, address: address, generation: generation
    ) { try await $0.flags(uids) }
    return ["flags": flags.map { ["uid": Double($0.key), "flags": $0.value] as [String: Any] }]
  }

  func imapStore(
    connection: String, address: String, generation: String, session: String, uid: UInt32,
    flag: ImapStoredFlag, set: Bool
  ) async throws -> [String: Any] {
    guard uid > 0 else { throw RegistrationError.unavailable }
    try await imapCommand(session, connection: connection, address: address, generation: generation)
    {
      try await $0.store(uid, flag: flag, set: set)
    }
    return [:]
  }

  // A move or copy resolves `{ uidValidity, uid }` where the server reported the message went.
  func imapMove(
    connection: String, address: String, generation: String, session: String, uid: UInt32,
    destination: String, received: (@MainActor (ImapCopy?) -> Void)? = nil
  ) async throws -> [String: Any] {
    guard uid > 0, Self.imapFolderName(destination) else { throw RegistrationError.unavailable }
    return Self.receiptReply(
      try await imapCommand(
        session, connection: connection, address: address, generation: generation,
        received: received
      ) {
        try await $0.move(uid, to: destination)
      })
  }

  func imapCopy(
    connection: String, address: String, generation: String, session: String, uid: UInt32,
    destination: String, received: (@MainActor (ImapCopy?) -> Void)? = nil
  ) async throws -> [String: Any] {
    guard uid > 0, Self.imapFolderName(destination) else { throw RegistrationError.unavailable }
    return Self.receiptReply(
      try await imapCommand(
        session, connection: connection, address: address, generation: generation,
        received: received
      ) {
        try await $0.copy(uid, to: destination)
      })
  }

  func imapExpunge(
    connection: String, address: String, generation: String, session: String, uid: UInt32
  ) async throws -> [String: Any] {
    guard uid > 0 else { throw RegistrationError.unavailable }
    try await imapCommand(session, connection: connection, address: address, generation: generation)
    {
      try await $0.expunge(uid)
    }
    return [:]
  }

  nonisolated static func receiptReply(_ receipt: ImapCopy?) -> [String: Any] {
    receipt.map { ["uidValidity": Double($0.uidValidity), "uid": Double($0.uid)] } ?? [:]
  }

  // The server's search of one folder for a short text or a Sent copy's Message-ID: its newest
  // matches, at most 200, and how many matched in all. `below` leaves out the UIDs from there on.
  func imapSearch(
    connection: String, address: String, generation: String, session: String, folder: String,
    for criterion: ImapSearchCriterion, newest: Int, below: UInt32? = nil
  ) async throws -> [String: Any] {
    guard Self.imapFolderName(folder), Self.imapCriterion(criterion), (1...200).contains(newest)
    else { throw RegistrationError.unavailable }
    let matches = try await imapCommand(
      session, connection: connection, address: address, generation: generation
    ) { try await $0.search(folder, for: criterion, newest: newest, below: below) }
    return [
      "uidValidity": Double(matches.uidValidity), "uids": matches.uids.map(Double.init),
      "total": Double(matches.total),
    ]
  }

  // A text and senders without control characters, or a Message-ID TypeScript wrote without its
  // angle brackets, which a quoted IMAP search carries unchanged. Only a query's fields leave its
  // text empty.
  private nonisolated static func imapCriterion(_ criterion: ImapSearchCriterion) -> Bool {
    let plain = { (text: String) in
      text.count <= 200 && text.rangeOfCharacter(from: .controlCharacters) == nil
    }
    switch criterion {
    case .text(let text, let fields):
      return plain(text) && fields.count <= 50
        && fields.allSatisfy {
          guard case .from(let from) = $0 else { return true }
          return !from.isEmpty && plain(from)
        }
    case .messageId(let messageId):
      return messageId.count <= 300
        && messageId.range(
          of: #"^[^\s\p{Cc}<>"\\@]+@[^\s\p{Cc}<>"\\@]+$"#, options: .regularExpression)
          != nil
    }
  }

  // Appends a Sent copy TypeScript composed, read, to the folder. Filing is a provider write, so it
  // needs a current device proof.
  func imapAppend(
    connection: String, address: String, generation: String, session: String, folder: String,
    segments: [Any], permitted: @MainActor () -> Bool = { true },
    gate: RegistrationOperationGate? = nil
  ) async throws -> [String: Any] {
    guard Self.imapFolderName(folder) else { throw RegistrationError.unavailable }
    let product = try mailboxAccount(connection)
    let message = try await outgoingMessage(segments: segments, owner: product.productAccountId)
    try await requireTrustedDevice(product)
    guard permitted() else { throw RegistrationError.unavailable }
    _ = try await outside(gate) {
      try await imapCommand(
        session, connection: connection, address: address, generation: generation
      ) { try await $0.append(folder, message: message, flags: [.seen], date: nil) }
    }
    return [:]
  }

  // Appends a message moved from another Mailbox Connection, byte for byte. Filing it is a
  // provider write, so it needs a current device proof. The bytes are never stored or logged.
  func imapAppendMoved(
    connection: String, address: String, generation: String, session: String, folder: String,
    message: Data, flags: [ImapStoredFlag], date: Date?, permitted: @MainActor () -> Bool
  ) async throws -> [String: Any] {
    guard Self.imapFolderName(folder), !message.isEmpty, message.count <= 40 * 1024 * 1024,
      !flags.contains(.deleted)
    else { throw RegistrationError.unavailable }
    try await requireTrustedDevice(try mailboxAccount(connection))
    // The connection may have moved to another Profile while the device proof was checked.
    guard permitted() else { throw RegistrationError.unavailable }
    return Self.receiptReply(
      try await imapCommand(
        session, connection: connection, address: address, generation: generation
      ) { try await $0.append(folder, message: message, flags: flags, date: date) })
  }

  private nonisolated static func imapUids(_ uids: [UInt32]) -> Bool {
    (1...200).contains(uids.count) && uids.allSatisfy { $0 > 0 }
  }

  // Closes the connection's session, cancelling a command in flight; an unknown one is ignored.
  func imapClose(connection: String, session id: String) {
    if imapHandles[id]?.connection == connection { closeImapSession(id) }
  }

  // Runs one command on an open session of this connection generation. A closed, expired or stale
  // session is refused, and so is a command while another is in flight.
  private func imapCommand<Value: Sendable>(
    _ id: String, connection: String, address: String, generation: String,
    received: (@MainActor (Value) -> Void)? = nil,
    _ work: @escaping @Sendable (any ImapSession) async throws -> Value
  ) async throws -> Value {
    closeStaleImapSessions()
    let handle = try currentImapHandle(
      id, connection: connection, address: address, generation: generation)
    guard handle.command == nil else { throw RegistrationError.unavailable }
    let session = handle.session
    defer {
      handle.command = nil
      handle.used = .now
    }
    // Closing answers the caller at once and cancels the command, which closes its transport.
    let value: Value = try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Value, any Error>) in
      let reply = SingleReply<Value>(continuation)
      let command = Task { @MainActor in
        do {
          let value = try await work(session)
          received?(value)
          reply.resume(.success(value))
        } catch {
          reply.resume(.failure(error))
        }
      }
      handle.command = {
        command.cancel()
        reply.resume(.failure(PrivateInboxError.mailboxInvalidated))
      }
    }
    _ = try currentImapHandle(id, connection: connection, address: address, generation: generation)
    return value
  }

  private func currentImapHandle(
    _ id: String, connection: String, address: String, generation: String
  ) throws -> ImapHandle {
    guard let handle = imapHandles[id], handle.connection == connection,
      handle.address == address, handle.generation.uuidString == generation,
      (try? mailboxAccount(connection)) != nil,
      (try? imapConnection(connection))?.2.receipt.subject == handle.subject
    else { throw PrivateInboxError.mailboxInvalidated }
    return handle
  }

  // Closes sessions from another connection generation or an unverified connection, and those
  // unused or open longer than their limits.
  func closeStaleImapSessions() {
    let now = ContinuousClock.now
    for (id, handle) in imapHandles
    where handle.generation != mailboxGenerations[handle.connection]
      || !verifiedMailboxes.contains(handle.connection)
      || (handle.command == nil && now - handle.used > imapSessionLimits.idle)
      || now - handle.opened > imapSessionLimits.lifetime
    {
      closeImapSession(id)
    }
  }

  private func closeImapSession(_ id: String) {
    guard let handle = imapHandles.removeValue(forKey: id) else { return }
    handle.command?()
    let session = handle.session
    Task { await session.close() }
  }

  // Closes abandoned sessions while any are open.
  private func scheduleImapSweep() {
    guard imapSweep == nil else { return }
    imapSweep = Task { [weak self] in
      while let interval = self?.imapSessionLimits.idle {
        try? await Task.sleep(for: interval / 2)
        guard let self else { return }
        closeStaleImapSessions()
        if imapHandles.isEmpty {
          imapSweep = nil
          return
        }
      }
    }
  }
}

// An open IMAP session and the connection generation it belongs to.
@MainActor final class ImapHandle {
  let connection: String
  let address: String
  let generation: UUID
  let subject: String
  let session: any ImapSession
  let opened = ContinuousClock.now
  var used = ContinuousClock.now
  // Cancels the command in flight.
  var command: (() -> Void)?

  init(
    connection: String, address: String, generation: UUID, subject: String,
    session: any ImapSession
  ) {
    self.connection = connection
    self.address = address
    self.generation = generation
    self.subject = subject
    self.session = session
  }
}

struct ImapSessionLimits {
  var idle = Duration.seconds(60)
  // Longer than the longest IDLE wait.
  var lifetime = Duration.seconds(900)
  var perConnection = 4
}
