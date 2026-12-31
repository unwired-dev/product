public import Foundation
public import MailDomain

/// What one Mail Profile can show of its calendars for some days.
public struct CalendarSnapshot: Sendable, Equatable {
  public struct Source: Sendable, Equatable, Identifiable {
    public let connection: CalendarConnection
    /// Nil until the account's calendars were listed once.
    public let calendars: [PersonalCalendar]?
    /// Whether the newest try to list the account's calendars failed.
    public let isUnlisted: Bool
    public var id: String { connection.id }
  }

  public let sources: [Source]
  public let events: [CalendarEvent]
  /// When the oldest of what a selected calendar shows for the days was read, where any of it was.
  public let updated: [PersonalCalendar.ID: Date]
  /// The parts of the days for which a selected calendar's events were never read.
  public let missing: [PersonalCalendar.ID: [DateInterval]]
}

/// Reads the selected calendars and keeps what it read for use offline. Events are kept in blocks of
/// 28 days, each with the time it was read. Only the newest blocks are saved, but a window keeps
/// what this process read.
public actor CalendarLibrary {
  private struct Block: Codable {
    var read: Date
    var events: [CalendarEvent]
  }

  private struct Account: Codable {
    var calendars: [PersonalCalendar]
    var events: [String: [Int: Block]] = [:]
  }

  private struct Document: Codable {
    var accounts: [String: Account] = [:]
  }

  static let blockLength: TimeInterval = 28 * 86_400
  static let keptBlocks = 4
  private static let pageLimit = 40

  private let operations: any CalendarOperations
  private let now: @Sendable () -> Date
  private var document: Document?
  private var revision = 0
  private var unsaved = false
  private var saving = false
  private var requests = 0
  /// The newest request whose answer each block holds, by calendar.
  private var answered: [PersonalCalendar.ID: [Int: Int]] = [:]
  /// The newest request whose answer had each event, wherever the event was then.
  private var seen: [CalendarEvent.ID: Int] = [:]
  /// The same for each connection's list of calendars.
  private var listed: [String: Int] = [:]
  /// How the newest request for each connection's list ended.
  private var listings: [String: (request: Int, failed: Bool)] = [:]

  public init(
    _ operations: any CalendarOperations, now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.operations = operations
    self.now = now
  }

  /// What is already on this device, without days only its calendars. Reading it needs no connection.
  public func cached(profile: String, days: DateInterval?, in zone: TimeZone = .current)
    async throws -> CalendarSnapshot
  {
    let connections = try await connections()
    let accounts = document?.accounts ?? [:]
    let blocks = days.map { Array(Self.blocks($0)) } ?? []
    let shown = days.map {
      DateInterval(start: $0.start - 86_400, duration: $0.duration + 2 * 86_400)
    }
    // Half days reach every date, also where clocks change.
    let dates = Set(
      days.map { stride(from: $0.start, to: $0.end, by: 43_200) }?
        .map { CalendarDate($0, in: zone) } ?? [])
    var events: [CalendarEvent] = []
    var updated: [PersonalCalendar.ID: Date] = [:]
    var missing: [PersonalCalendar.ID: [DateInterval]] = [:]
    let sources = connections.filter { $0.profile == profile }.map { connection in
      let account = accounts[connection.id]
      for calendar in connection.selected {
        guard let shown else { continue }
        let id = PersonalCalendar.ID(connection: connection.id, calendar: calendar)
        let kept = account?.events[calendar] ?? [:]
        let unread = blocks.filter { kept[$0] == nil }
        if !unread.isEmpty { missing[id] = unread.map { Self.span($0, margin: 0) } }
        var reads = blocks.compactMap { kept[$0]?.read }
        // An event can be kept with another block than its day's, and is as old as that block.
        for block in kept.values {
          let near = block.events.filter { Self.holds(shown, $0) }
          events += near
          // An event that the person declined does not show, so its age says nothing.
          if near.contains(where: { event in
            !event.declined && dates.contains { event.occurs(on: $0, in: zone) }
          }) {
            reads.append(block.read)
          }
        }
        updated[id] = reads.min()
      }
      return CalendarSnapshot.Source(
        connection: connection, calendars: account?.calendars,
        isUnlisted: listings[connection.id]?.failed == true)
    }
    return CalendarSnapshot(
      sources: sources, events: events, updated: updated, missing: missing)
  }

  /// Reads the calendar lists and the selected calendars' events for some days, or only the lists
  /// without days. One account's or calendar's failure leaves the others read. Returns the accounts
  /// that could not be read fully.
  public func refresh(profile: String, days: DateInterval?) async throws -> Set<String> {
    var failed: Set<String> = []
    for connection in try await connections()
    where connection.profile == profile && !connection.needsSignIn {
      do {
        try await list(connection)
        guard let days else { continue }
        for calendar in connection.selected.sorted() {
          do {
            try await read(.init(connection: connection.id, calendar: calendar), days)
          } catch CalendarFailure.removed { continue } catch let error as CalendarFailure {
            throw error
          } catch { failed.insert(connection.id) }
          try Task.checkCancellation()
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch CalendarFailure.removed { continue } catch { failed.insert(connection.id) }
    }
    try Task.checkCancellation()
    await save()
    return failed
  }

  /// Deletes what is still saved of connections and calendars that are gone.
  public func clean() async throws {
    _ = try await connections()
    await save()
  }

  /// Returns the connection's ID.
  @discardableResult public func connect(
    profile: String, renewing: String? = nil, suggesting address: String?
  ) async throws -> String {
    try await operations.connect(profile: profile, renewing: renewing, suggesting: address)
  }

  /// Removes the permission from this device and everything read with it.
  public func disconnect(_ connection: String) async throws {
    try await operations.disconnect(connection)
    // It is done. What cannot be cleaned now does not show, and goes with the next change.
    try? await clean()
  }

  public func select(_ calendars: Set<String>, connection: String) async throws {
    try await operations.select(calendars, connection: connection)
    try? await clean()
  }

  // The connections, after dropping what was kept for removed ones and unselected calendars.
  private func connections() async throws -> [CalendarConnection] {
    try await open()
    let connections = try await operations.connections()
    let known = Dictionary(uniqueKeysWithValues: connections.map { ($0.id, $0.selected) })
    for (id, account) in document?.accounts ?? [:] {
      if let selected = known[id] {
        let kept = account.events.filter { selected.contains($0.key) }
        if kept.count != account.events.count {
          document?.accounts[id]?.events = kept
          unsaved = true
        }
      } else {
        document?.accounts[id] = nil
        unsaved = true
      }
    }
    return connections
  }

  private func open() async throws {
    guard document == nil else { return }
    let stored = try await operations.cache()
    guard document == nil else { return }
    revision = stored.revision
    document = Self.document(stored)
  }

  // The cache only repeats what Google holds, so an unreadable one is read again.
  private static func document(_ stored: StoredPreferences) -> Document {
    stored.document.flatMap { try? JSONDecoder().decode(Document.self, from: Data($0.utf8)) }
      ?? Document()
  }

  private func list(_ connection: CalendarConnection) async throws {
    requests += 1
    let request = requests
    func settle(failed: Bool) {
      guard request > listings[connection.id]?.request ?? 0 else { return }
      listings[connection.id] = (request, failed)
    }
    let calendars: [PersonalCalendar]
    do {
      calendars = try await pages {
        try GoogleCalendarPages.calendars(
          try await operations.calendars(connection.id, page: $0), connection: connection)
      }
      try await requireCurrent(connection.id)
    } catch {
      if !Task.isCancelled { settle(failed: true) }
      throw error
    }
    settle(failed: false)
    guard request > listed[connection.id] ?? 0 else { return }
    listed[connection.id] = request
    // A selected calendar that the account stopped listing stays, so that it can be unselected.
    let known = document?.accounts[connection.id]?.calendars ?? []
    let unlisted = connection.selected.subtracting(calendars.map(\.id.calendar)).sorted().map {
      id in
      known.first { $0.id.calendar == id }
        ?? PersonalCalendar(
          id: .init(connection: connection.id, calendar: id), name: id,
          account: connection.address, color: nil)
    }
    guard document?.accounts[connection.id]?.calendars != calendars + unlisted else { return }
    document?.accounts[connection.id, default: Account(calendars: [])].calendars =
      calendars + unlisted
    unsaved = true
  }

  private func read(_ calendar: PersonalCalendar.ID, _ days: DateInterval) async throws {
    for block in Self.blocks(days) {
      let started = now()
      requests += 1
      let request = requests
      let span = Self.span(block)
      var events = try await pages {
        try GoogleCalendarPages.events(
          try await operations.events(calendar, in: span, page: $0), calendar: calendar)
      }
      try await requireCurrent(calendar.connection, selecting: calendar.calendar)
      // A later request can be answered first. An event that it had has a newer time since, and may
      // even be gone from there.
      events.removeAll { request < seen[$0.id] ?? 0 }
      for event in events { seen[event.id] = request }
      // Another week's read shares the block.
      guard request > answered[calendar]?[block] ?? 0 else { continue }
      answered[calendar, default: [:]][block] = request
      var blocks = document?.accounts[calendar.connection]?.events[calendar.calendar] ?? [:]
      blocks[block] = Block(read: started, events: events)
      document?.accounts[calendar.connection]?.events[calendar.calendar] = Self.reconciled(blocks)
      unsaved = true
    }
  }

  /// Keeps each event only with the newest read that has it. An older copy also goes where a newer
  /// read covers its time without it: the event was cancelled or moved.
  private static func reconciled(_ blocks: [Int: Block]) -> [Int: Block] {
    var blocks = blocks
    var known: Set<CalendarEvent.ID> = []
    var newer: [DateInterval] = []
    for (block, copy) in blocks.sorted(by: { $0.value.read > $1.value.read }) {
      blocks[block]?.events.removeAll { event in
        known.contains(event.id) || newer.contains { holds($0, event) }
      }
      known.formUnion(copy.events.map(\.id))
      newer.append(span(block))
    }
    return blocks
  }

  private static func newest(_ blocks: [Int: Block]) -> [Int: Block] {
    let kept = blocks.sorted { $0.value.read > $1.value.read }.prefix(keptBlocks)
    return Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
  }

  // Takes what another library of this account saved, except where this one read later.
  private func merge(_ other: Document) {
    for (id, theirs) in other.accounts {
      guard var mine = document?.accounts[id] else {
        document?.accounts[id] = theirs
        continue
      }
      for (calendar, blocks) in theirs.events {
        mine.events[calendar] = Self.reconciled(
          blocks.merging(mine.events[calendar] ?? [:]) { $0.read > $1.read ? $0 : $1 })
      }
      document?.accounts[id] = mine
    }
  }

  // An answer that arrives after a removal must not bring the calendar back.
  private func requireCurrent(_ id: String, selecting calendar: String? = nil) async throws {
    guard let connection = try await operations.connections().first(where: { $0.id == id }),
      calendar.map(connection.selected.contains) ?? true
    else { throw CalendarFailure.removed }
    try Task.checkCancellation()
  }

  private func pages<Item>(_ page: (String?) async throws -> GoogleCalendarPages.Page<Item>)
    async throws -> [Item]
  {
    var items: [Item] = []
    var next: String?
    for _ in 0..<Self.pageLimit {
      try Task.checkCancellation()
      let answer = try await page(next)
      items += answer.items
      next = answer.next
      if next == nil { return items }
    }
    // A partial day must never look complete.
    throw CocoaError(.coderReadCorrupt)
  }

  // A failed save keeps what this process already read; the next change saves it again.
  private func save() async {
    guard !saving else { return }
    saving = true
    defer { saving = false }
    var conflicts = 0
    while unsaved, var document {
      unsaved = false
      document.accounts = document.accounts.mapValues {
        Account(calendars: $0.calendars, events: $0.events.mapValues(Self.newest))
      }
      do {
        let data = try JSONEncoder().encode(document)
        revision = try await operations.saveCache(
          String(decoding: data, as: UTF8.self), expected: revision)
      } catch CalendarFailure.conflict where conflicts < 3 {
        conflicts += 1
        unsaved = true
        do {
          let stored = try await operations.cache()
          revision = stored.revision
          merge(Self.document(stored))
          _ = try await connections()
        } catch { return }
      } catch {
        unsaved = true
        return
      }
    }
  }

  /// What a block asks Google for. Google places an all-day event by the calendar's own time zone,
  /// up to 14 hours away.
  private static func span(_ block: Int, margin: TimeInterval = 86_400) -> DateInterval {
    DateInterval(
      start: Date(timeIntervalSince1970: TimeInterval(block) * blockLength - margin),
      duration: blockLength + 2 * margin)
  }

  /// Whether Google's answer for the span surely has the event, if it still exists.
  private static func holds(_ span: DateInterval, _ event: CalendarEvent) -> Bool {
    switch event.time {
    case .timed(let start, let end): return start < span.end && end > span.start
    case .allDay(let first, let end):
      let zones: TimeInterval = 14 * 3_600
      guard let start = first.interval(in: .gmt)?.start, let end = end.interval(in: .gmt)?.start
      else { return false }
      return start + zones < span.end && end - zones > span.start
    }
  }

  private static func blocks(_ days: DateInterval) -> ClosedRange<Int> {
    let first = Int((days.start.timeIntervalSince1970 / blockLength).rounded(.down))
    let last = Int((days.end.timeIntervalSince1970 / blockLength).rounded(.up)) - 1
    return first...max(first, last)
  }
}
