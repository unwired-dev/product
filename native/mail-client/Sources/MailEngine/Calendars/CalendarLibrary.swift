public import Foundation
public import MailDomain

/// What one Mail Profile can show of its calendars for some days.
public struct CalendarSnapshot: Sendable, Equatable {
  public struct Source: Sendable, Equatable, Identifiable {
    public let connection: CalendarConnection
    /// Nil until the account's calendars were listed once.
    public let calendars: [PersonalCalendar]?
    public var id: String { connection.id }

    public init(connection: CalendarConnection, calendars: [PersonalCalendar]?) {
      self.connection = connection
      self.calendars = calendars
    }
  }

  public let sources: [Source]
  public let events: [CalendarEvent]
  /// When the least recently read selected calendar was read. Nil when none covers the days.
  public let updated: Date?
  /// Selected calendars whose events for these days were never read.
  public let missing: Set<PersonalCalendar.ID>

  public init(
    sources: [Source], events: [CalendarEvent], updated: Date?, missing: Set<PersonalCalendar.ID>
  ) {
    self.sources = sources
    self.events = events
    self.updated = updated
    self.missing = missing
  }
}

/// Reads the selected calendars and keeps what it read for use offline. Events are kept in blocks of
/// 28 days, each with the time it was read.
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

  public init(
    _ operations: any CalendarOperations, now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.operations = operations
    self.now = now
  }

  /// What is already on this device. Reading it needs no connection.
  public func cached(profile: String, days: DateInterval) async throws -> CalendarSnapshot {
    let connections = try await connections()
    let accounts = document?.accounts ?? [:]
    let blocks = Self.blocks(days)
    var events: [CalendarEvent.ID: (read: Date, event: CalendarEvent)] = [:]
    var missing: Set<PersonalCalendar.ID> = []
    var updated: Date?
    let sources = connections.filter { $0.profile == profile }.map { connection in
      let account = accounts[connection.id]
      for calendar in connection.selected {
        for block in blocks {
          guard let kept = account?.events[calendar]?[block] else {
            missing.insert(.init(connection: connection.id, calendar: calendar))
            continue
          }
          updated = min(updated ?? kept.read, kept.read)
          for event in kept.events where kept.read > events[event.id]?.read ?? .distantPast {
            events[event.id] = (kept.read, event)
          }
        }
      }
      return CalendarSnapshot.Source(connection: connection, calendars: account?.calendars)
    }
    return CalendarSnapshot(
      sources: sources, events: events.values.map(\.event), updated: updated, missing: missing)
  }

  /// Reads the calendar lists and the selected calendars' events for some days. One account's or
  /// calendar's failure leaves the others read; the first one is thrown at the end.
  public func refresh(profile: String, days: DateInterval) async throws {
    var failure: (any Error)?
    for connection in try await connections()
    where connection.profile == profile && !connection.needsSignIn {
      do {
        try await list(connection)
        for calendar in connection.selected.sorted() {
          do {
            try await read(.init(connection: connection.id, calendar: calendar), days)
          } catch CalendarFailure.removed { continue } catch let error as CalendarFailure {
            throw error
          } catch { failure = failure ?? error }
          try Task.checkCancellation()
        }
      } catch is CancellationError { throw CancellationError() } catch {
        failure = failure ?? error
      }
    }
    await save()
    if let failure { throw failure }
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
    _ = try await connections()
    await save()
  }

  public func select(_ calendars: Set<String>, connection: String) async throws {
    try await operations.select(calendars, connection: connection)
    _ = try await connections()
    await save()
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
    // The cache only repeats what Google holds, so an unreadable one is read again.
    document =
      stored.document.flatMap { try? JSONDecoder().decode(Document.self, from: Data($0.utf8)) }
      ?? Document()
  }

  private func list(_ connection: CalendarConnection) async throws {
    let calendars = try await pages {
      try GoogleCalendarPages.calendars(
        try await operations.calendars(connection.id, page: $0), connection: connection)
    }
    try await requireCurrent(connection.id)
    document?.accounts[connection.id, default: Account(calendars: [])].calendars = calendars
    unsaved = true
  }

  private func read(_ calendar: PersonalCalendar.ID, _ days: DateInterval) async throws {
    for block in Self.blocks(days) {
      let started = now()
      // Google places an all-day event by the calendar's own time zone, up to 14 hours away.
      let span = DateInterval(
        start: Self.start(block) - 86_400, duration: Self.blockLength + 2 * 86_400)
      let events = try await pages {
        try GoogleCalendarPages.events(
          try await operations.events(calendar, in: span, page: $0), calendar: calendar)
      }
      try await requireCurrent(calendar.connection, selecting: calendar.calendar)
      var blocks = document?.accounts[calendar.connection]?.events[calendar.calendar] ?? [:]
      blocks[block] = Block(read: started, events: events)
      let kept = blocks.sorted { $0.value.read > $1.value.read }.prefix(Self.keptBlocks)
      document?.accounts[calendar.connection]?.events[calendar.calendar] = Dictionary(
        uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
      unsaved = true
    }
  }

  // An answer that arrives after a removal must not bring the calendar back.
  private func requireCurrent(_ id: String, selecting calendar: String? = nil) async throws {
    guard let connection = try await operations.connections().first(where: { $0.id == id }),
      calendar.map(connection.selected.contains) ?? true
    else { throw CalendarFailure.removed }
  }

  private func pages<Item>(_ page: (String?) async throws -> GoogleCalendarPages.Page<Item>)
    async throws -> [Item]
  {
    var items: [Item] = []
    var next: String?
    for _ in 0..<Self.pageLimit {
      let answer = try await page(next)
      items += answer.items
      next = answer.next
      if next == nil { return items }
      try Task.checkCancellation()
    }
    // A partial day must never look complete.
    throw CocoaError(.coderReadCorrupt)
  }

  // A failed save keeps what this process already read; the next change saves it again.
  private func save() async {
    guard !saving else { return }
    saving = true
    defer { saving = false }
    while unsaved, let document {
      unsaved = false
      do {
        let data = try JSONEncoder().encode(document)
        revision = try await operations.saveCache(
          String(decoding: data, as: UTF8.self), expected: revision)
      } catch {
        unsaved = true
        return
      }
    }
  }

  private static func start(_ block: Int) -> Date {
    Date(timeIntervalSince1970: TimeInterval(block) * blockLength)
  }

  private static func blocks(_ days: DateInterval) -> ClosedRange<Int> {
    let first = Int((days.start.timeIntervalSince1970 / blockLength).rounded(.down))
    let last = Int((days.end.timeIntervalSince1970 / blockLength).rounded(.up)) - 1
    return first...max(first, last)
  }
}
