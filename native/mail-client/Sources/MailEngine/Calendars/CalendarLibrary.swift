public import Foundation
public import MailDomain

/// What one Mail Profile can show of its calendars for some days.
public struct CalendarSnapshot: Sendable, Equatable {
  public struct Source: Sendable, Equatable, Identifiable {
    public let connection: CalendarConnection
    /// Only the selected ones until the account's calendars were listed once.
    public let calendars: [PersonalCalendar]
    /// Whether the newest try to list the account's calendars failed.
    public let isUnlisted: Bool
    public var id: String { connection.id }
  }

  /// When something was read. The older of two reads is the one that was made first, also where the
  /// clock was set back between them.
  public struct Read: Sendable, Equatable, Comparable {
    /// The time on the clock then.
    public let date: Date
    fileprivate let order: Date
    /// The same moment on the clock that nobody can set. Nil for a read of an earlier launch whose
    /// time is still to come, so that nobody knows how long ago it was.
    public let instant: ContinuousClock.Instant?
    public static func < (first: Read, second: Read) -> Bool { first.order < second.order }
  }

  /// Some of the days, and when a calendar's events in them were read. Nil when they never were.
  public struct Part: Sendable, Equatable {
    public let days: DateInterval
    public let read: Read?
    /// Whether the newest request for them failed.
    public let hasFailed: Bool
  }

  public let sources: [Source]
  public let events: [CalendarEvent]
  /// What is known of the days for each selected calendar.
  public let parts: [PersonalCalendar.ID: [Part]]
  /// When each event was read, which can be with other days than its own.
  public let reads: [CalendarEvent.ID: Read]
}

/// Reads the selected calendars and keeps what it read for use offline. Events are kept in blocks of
/// 28 days, each with the time it was read. Only the newest blocks are saved, but a window keeps
/// what this process read.
public actor CalendarLibrary {
  private struct Block: Codable {
    var read: Date
    /// Tells which of two reads is newer: `read`, or just after the one before it where the clock was
    /// set back.
    var order: Date
    var events: [CalendarEvent]
    /// Not saved: it means nothing after a restart.
    var instant: ContinuousClock.Instant?
    var shown: CalendarSnapshot.Read { .init(date: read, order: order, instant: instant) }

    private enum CodingKeys: CodingKey { case read, order, events }
  }

  private struct Account: Codable {
    var calendars: [PersonalCalendar]
    var events: [String: [Int: Block]] = [:]
    /// Events that were added here, one in each, until a later read covers their days. Nil in a cache
    /// from before the apps added events.
    var added: [Block]?
    /// The order of the provider's newest answer to adding each event, also that it was deleted, or of
    /// the later read that has it. Just after the addition where a later read lacks it. Another process
    /// can save an older copy at any time later. Nil in a cache from before the apps added events.
    var answered: [CalendarEvent.ID: Date]?

    /// Drops the added events that a later read has, or lacks on their days: they were deleted.
    mutating func settle() {
      for copy in added ?? [] {
        for event in copy.events {
          let later = (events[event.id.calendar.calendar] ?? [:]).filter {
            $0.value.order > copy.order
          }
          let having = later.values.filter { $0.events.contains { $0.id == event.id } }
          guard
            !having.isEmpty
              || later.keys.contains(where: {
                CalendarLibrary.holds(CalendarLibrary.span($0), event)
              })
          else { continue }
          // A read that lacks it says nothing of other days, where an older one can have it.
          let order = having.map(\.order).max() ?? copy.order + 0.0005
          answered = (answered ?? [:]).merging([event.id: order]) { max($0, $1) }
          added?.removeAll { $0.order == copy.order && $0.events.contains { $0.id == event.id } }
        }
      }
    }
  }

  private struct Document: Codable {
    var accounts: [String: Account] = [:]
  }

  static let blockLength: TimeInterval = 28 * 86_400
  static let keptBlocks = 4
  private static let pageLimit = 40

  private let operations: any CalendarOperations
  private let now: @Sendable () -> Date
  private let instant: @Sendable () -> ContinuousClock.Instant
  private var document: Document?
  private var revision = 0
  private var unsaved = false
  private var saving: Task<Void, Never>?
  /// Calendars whose dropped events can still be in the saved document.
  private var undeleted: Set<PersonalCalendar.ID> = []
  /// The order of the newest read of events.
  private var latest = Date.distantPast
  /// The order of the newest read that had each event, wherever the event was then, or of the answer
  /// to adding it.
  private var seen: [CalendarEvent.ID: Date] = [:]
  private var requests = 0
  /// The newest request of this process for each block, and how it ended.
  private var outcomes: [PersonalCalendar.ID: [Int: (request: Int, failed: Bool)]] = [:]
  /// A number for each time a selected calendar was chosen. A request settles only for its own.
  private var choices: [PersonalCalendar.ID: Int] = [:]
  /// The newest request that answered with each connection's list of calendars.
  private var listed: [String: Int] = [:]
  /// How the newest request for each connection's list ended.
  private var listings: [String: (request: Int, failed: Bool)] = [:]

  public init(
    _ operations: any CalendarOperations, now: @escaping @Sendable () -> Date = { Date() },
    instant: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
  ) {
    self.operations = operations
    self.now = now
    self.instant = instant
  }

  /// What is already on this device, without days only its calendars. Reading it needs no connection.
  public func cached(profile: String, days: DateInterval?) async throws -> CalendarSnapshot {
    let connections = try await connections()
    let accounts = document?.accounts ?? [:]
    let blocks = days.map { Array(Self.blocks($0)) } ?? []
    let shown = days.map {
      DateInterval(start: $0.start - 86_400, duration: $0.duration + 2 * 86_400)
    }
    var events: [CalendarEvent] = []
    var parts: [PersonalCalendar.ID: [CalendarSnapshot.Part]] = [:]
    var reads: [CalendarEvent.ID: CalendarSnapshot.Read] = [:]
    let sources = connections.filter { $0.profile == profile }.map { connection in
      let account = accounts[connection.id]
      let added = account?.added ?? []
      let new = Set(added.flatMap(\.events).map(\.id))
      for calendar in connection.selected {
        guard let shown else { continue }
        let id = PersonalCalendar.ID(connection: connection.id, calendar: calendar)
        let kept = account?.events[calendar] ?? [:]
        parts[id] = blocks.map {
          .init(
            days: Self.span($0, margin: 0), read: kept[$0]?.shown,
            hasFailed: outcomes[id]?[$0]?.failed == true)
        }
        // An event can be kept with another block than its day's, and is as old as that block.
        for block in kept.values {
          for event in block.events where Self.holds(shown, event) && !new.contains(event.id) {
            events.append(event)
            reads[event.id] = block.shown
          }
        }
        for block in added {
          for event in block.events
          where event.id.calendar.calendar == calendar && Self.holds(shown, event) {
            events.append(event)
            reads[event.id] = block.shown
          }
        }
      }
      let listed = account?.calendars ?? []
      return CalendarSnapshot.Source(
        connection: connection, calendars: listed + Self.unlisted(connection, in: listed),
        isUnlisted: listings[connection.id]?.failed == true)
    }
    return CalendarSnapshot(sources: sources, events: events, parts: parts, reads: reads)
  }

  /// Reads the calendar lists and the selected calendars' events for some days, or only the lists
  /// without days. One account's or calendar's failure leaves the others read. Returns the accounts
  /// that could not be read fully.
  public func refresh(profile: String, days: DateInterval?) async throws -> Set<String> {
    requests += 1
    let request = requests
    var failed: Set<String> = []
    let connections = try await connections(), choices = choices
    for connection in connections
    where connection.profile == profile && !connection.needsSignIn {
      do {
        try await list(connection)
        guard let days else { continue }
        for calendar in connection.selected.sorted() {
          let calendar = PersonalCalendar.ID(connection: connection.id, calendar: calendar)
          do {
            try await read(calendar, days, choice: choices[calendar])
          } catch CalendarFailure.removed { continue } catch let error as CalendarFailure {
            throw error
          } catch { failed.insert(connection.id) }
          try Task.checkCancellation()
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch CalendarFailure.removed { continue } catch { failed.insert(connection.id) }
      try Task.checkCancellation()
      guard let days, failed.contains(connection.id) else { continue }
      // The blocks that it asked for have later requests.
      for calendar in connection.selected {
        let calendar = PersonalCalendar.ID(connection: connection.id, calendar: calendar)
        for block in Self.blocks(days) {
          settle(calendar, block, request, choice: choices[calendar], failed: true)
        }
      }
    }
    try Task.checkCancellation()
    await save()
    return failed
  }

  private func settle(
    _ calendar: PersonalCalendar.ID, _ block: Int, _ request: Int, choice: Int?, failed: Bool
  ) {
    guard let choice, choice == choices[calendar],
      request > outcomes[calendar]?[block]?.request ?? 0
    else { return }
    outcomes[calendar, default: [:]][block] = (request, failed)
  }

  /// Adds an event to its calendar and to what this device holds. Only the provider's answer that it
  /// has the event ends this without an error. Returns the event as the provider has it, which another
  /// device can have changed since.
  @discardableResult public func add(_ event: NewCalendarEvent, confirming: Bool) async throws
    -> CalendarEvent
  {
    let calendar = event.id.calendar
    let answer = try await operations.add(
      try GoogleCalendarPages.body(event), as: event.id, confirming: confirming)
    let found: CalendarEvent?
    do { found = try GoogleCalendarPages.event(answer, id: event.id) } catch {
      throw CalendarFailure.unconfirmed
    }
    guard let added = found else {
      await replace(event.id, with: nil)
      throw CalendarFailure.deleted
    }
    // It was added, whatever happens here: the next read shows it.
    try? await open()
    guard (try? await requireCurrent(calendar.connection, selecting: calendar.calendar)) != nil
    else { return added }
    await replace(event.id, with: added)
    return added
  }

  /// Keeps an event only as the provider has it now, or not at all once it was deleted. Copies from
  /// earlier reads go, also from ones that are still under way. A later read has the last word.
  private func replace(_ id: CalendarEvent.ID, with event: CalendarEvent?) async {
    try? await open()
    let read = now(), calendar = id.calendar
    latest = max(read, latest + 0.001)
    seen[id] = latest
    var account = document?.accounts[calendar.connection] ?? Account(calendars: [])
    account.events[calendar.calendar] = account.events[calendar.calendar].map(reconciled)
    account.added?.removeAll { $0.events.contains { $0.id == id } }
    account.answered = (account.answered ?? [:]).merging([id: latest]) { max($0, $1) }
    if let event {
      account.added =
        (account.added ?? []) + [
          Block(read: read, order: latest, events: [event], instant: instant())
        ]
    }
    document?.accounts[calendar.connection] = account
    unsaved = true
    // The calendar can have been removed meanwhile.
    _ = try? await connections()
    await save()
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
    await drop(from: connection, except: nil)
  }

  public func select(_ calendars: Set<String>, connection: String) async throws {
    if document == nil { _ = try await self.connections() }
    await save()
    // Events that could not be deleted would come back with their calendar at the next launch.
    guard undeleted.isDisjoint(with: calendars.map { .init(connection: connection, calendar: $0) })
    else { throw CocoaError(.fileWriteUnknown) }
    try await operations.select(calendars, connection: connection)
    await drop(from: connection, except: calendars)
  }

  // Needs no other lookup, so that a calendar that is chosen again starts empty. What cannot be saved
  // now is saved with the next change.
  private func drop(from connection: String, except selected: Set<String>?) async {
    try? await open()
    keep(selected, of: connection)
    await save()
  }

  /// Drops what was kept for calendars that are not selected, or for a connection that is gone.
  private func keep(_ selected: Set<String>?, of connection: String) {
    seen = seen.filter { event, _ in
      event.calendar.connection != connection
        || selected?.contains(event.calendar.calendar) == true
    }
    let chosen = Set(
      (selected ?? []).map { PersonalCalendar.ID(connection: connection, calendar: $0) })
    // Another process can have saved events of a calendar that this one never read.
    let dropped = choices.keys.filter { $0.connection == connection && !chosen.contains($0) }
    if !dropped.isEmpty {
      undeleted.formUnion(dropped)
      unsaved = true
    }
    choices = choices.filter { $0.key.connection != connection || chosen.contains($0.key) }
    for calendar in chosen where choices[calendar] == nil {
      requests += 1
      choices[calendar] = requests
    }
    outcomes = outcomes.filter { choices[$0.key] != nil }
    guard let account = document?.accounts[connection] else { return }
    guard let selected else {
      document?.accounts[connection] = nil
      unsaved = true
      return
    }
    let answered = (account.answered ?? [:]).keys.map(\.calendar.calendar)
    let gone = Set(account.events.keys).union(answered).subtracting(selected)
    guard !gone.isEmpty else { return }
    undeleted.formUnion(gone.map { .init(connection: connection, calendar: $0) })
    document?.accounts[connection]?.events = account.events.filter { selected.contains($0.key) }
    document?.accounts[connection]?.added?.removeAll {
      $0.events.contains { gone.contains($0.id.calendar.calendar) }
    }
    document?.accounts[connection]?.answered = account.answered?.filter {
      selected.contains($0.key.calendar.calendar)
    }
    unsaved = true
  }

  // The connections, after dropping what was kept for removed ones and unselected calendars.
  private func connections() async throws -> [CalendarConnection] {
    try await open()
    let connections = try await operations.connections()
    let known = Dictionary(uniqueKeysWithValues: connections.map { ($0.id, $0.selected) })
    let kept = choices.keys.map(\.connection) + (document?.accounts.keys.map(\.self) ?? [])
    for id in Set(kept).union(known.keys) { keep(known[id], of: id) }
    return connections
  }

  private func open() async throws {
    guard document == nil else { return }
    let stored = try await operations.cache()
    guard document == nil else { return }
    document = saved(stored)
  }

  // The cache only repeats what Google holds, so an unreadable one is read again.
  private func saved(_ stored: StoredPreferences) -> Document {
    revision = stored.revision
    var document =
      stored.document.flatMap { try? JSONDecoder().decode(Document.self, from: Data($0.utf8)) }
      ?? Document()
    let time = now(), instant = instant()
    func restored(_ block: Block) -> Block {
      latest = max(latest, block.order)
      guard block.read <= time else { return block }
      var block = block
      block.instant = instant - .seconds(time.timeIntervalSince(block.read))
      return block
    }
    document.accounts = document.accounts.mapValues {
      Account(
        calendars: $0.calendars, events: $0.events.mapValues { $0.mapValues(restored) },
        added: $0.added?.map(restored), answered: $0.answered)
    }
    for (event, order) in document.accounts.values.flatMap({ $0.answered ?? [:] }) {
      latest = max(latest, order)
      seen[event] = max(order, seen[event] ?? order)
    }
    return document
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
    // A selected calendar that the account stopped listing stays, so that it can be unselected, but
    // takes no more events.
    let known = document?.accounts[connection.id]?.calendars
    let current = Set(calendars.map(\.id))
    let kept =
      calendars
      + (known ?? []).filter {
        connection.selected.contains($0.id.calendar) && !current.contains($0.id)
      }.map { PersonalCalendar(id: $0.id, name: $0.name, account: $0.account, color: $0.color) }
    guard known != kept else { return }
    document?.accounts[connection.id, default: Account(calendars: [])].calendars = kept
    unsaved = true
  }

  /// The selected calendars that the saved list lacks, as before the first one or when a newer one
  /// could not be saved. Google's ID for an account's own calendar is its address.
  private static func unlisted(_ connection: CalendarConnection, in listed: [PersonalCalendar])
    -> [PersonalCalendar]
  {
    connection.selected.subtracting(listed.map(\.id.calendar)).sorted().map {
      PersonalCalendar(
        id: .init(connection: connection.id, calendar: $0), name: $0,
        account: connection.address, color: nil)
    }
  }

  private func read(_ calendar: PersonalCalendar.ID, _ days: DateInterval, choice: Int?)
    async throws
  {
    for block in Self.blocks(days) {
      let started = now(), instant = instant()
      latest = max(started, latest + 0.001)
      let order = latest
      requests += 1
      let request = requests
      let span = Self.span(block)
      let events: [CalendarEvent]
      do {
        events = try await pages {
          try GoogleCalendarPages.events(
            try await operations.events(calendar, in: span, page: $0), calendar: calendar)
        }
        try await requireCurrent(calendar.connection, selecting: calendar.calendar)
      } catch CalendarFailure.removed {
        throw CalendarFailure.removed
      } catch {
        if !Task.isCancelled { settle(calendar, block, request, choice: choice, failed: true) }
        throw error
      }
      settle(calendar, block, request, choice: choice, failed: false)
      for event in events { seen[event.id] = max(order, seen[event.id] ?? order) }
      var blocks = document?.accounts[calendar.connection]?.events[calendar.calendar] ?? [:]
      // Another week's read shares the block, and its later request can be answered first.
      if order > blocks[block]?.order ?? .distantPast {
        blocks[block] = Block(read: started, order: order, events: events, instant: instant)
      }
      document?.accounts[calendar.connection]?.events[calendar.calendar] = reconciled(blocks)
      document?.accounts[calendar.connection]?.settle()
      unsaved = true
    }
  }

  /// Keeps each event only with the newest read that has it, even one whose answer was replaced since.
  /// An older copy also goes where a newer read covers its time without it: the event was cancelled
  /// or moved.
  private func reconciled(_ blocks: [Int: Block]) -> [Int: Block] {
    var blocks = blocks
    var known: Set<CalendarEvent.ID> = []
    var newer: [DateInterval] = []
    for (block, copy) in blocks.sorted(by: { $0.value.order > $1.value.order }) {
      blocks[block]?.events.removeAll { event in
        known.contains(event.id) || copy.order < seen[event.id] ?? copy.order
          || newer.contains { Self.holds($0, event) }
      }
      known.formUnion(copy.events.map(\.id))
      newer.append(Self.span(block))
    }
    return blocks
  }

  private static func newest(_ blocks: [Int: Block]) -> [Int: Block] {
    let kept = blocks.sorted { $0.value.order > $1.value.order }.prefix(keptBlocks)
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
        mine.events[calendar] = blocks.merging(mine.events[calendar] ?? [:]) { theirs, mine in
          guard theirs.order == mine.order else {
            return theirs.order > mine.order ? theirs : mine
          }
          // Both are the same read. What one of them dropped since is gone.
          var both = mine
          let kept = Set(theirs.events.map(\.id))
          both.events.removeAll { !kept.contains($0.id) }
          return both
        }
      }
      mine.events = mine.events.mapValues(reconciled)
      if let answered = theirs.answered {
        mine.answered = (mine.answered ?? [:]).merging(answered) { max($0, $1) }
      }
      var known: Set<CalendarEvent.ID> = []
      mine.added = ((mine.added ?? []) + (theirs.added ?? [])).filter { added in
        added.events.allSatisfy {
          added.order >= seen[$0.id] ?? added.order && known.insert($0.id).inserted
        }
      }
      mine.settle()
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
    let task = saving ?? Task { await write() }
    saving = task
    await task.value
  }

  private func write() async {
    defer { saving = nil }
    var conflicts = 0
    while unsaved, var document {
      unsaved = false
      let deleted = undeleted
      undeleted = []
      document.accounts = document.accounts.mapValues {
        Account(
          calendars: $0.calendars, events: $0.events.mapValues(Self.newest), added: $0.added,
          answered: $0.answered)
      }
      do {
        let data = try JSONEncoder().encode(document)
        revision = try await operations.saveCache(
          String(decoding: data, as: UTF8.self), expected: revision)
      } catch CalendarFailure.conflict where conflicts < 3 {
        conflicts += 1
        unsaved = true
        undeleted.formUnion(deleted)
        do {
          let stored = try await operations.cache()
          merge(saved(stored))
          _ = try await connections()
        } catch { return }
      } catch {
        unsaved = true
        undeleted.formUnion(deleted)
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
