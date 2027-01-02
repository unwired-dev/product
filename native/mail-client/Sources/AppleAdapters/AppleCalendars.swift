import Foundation
import MailDomain
import PrivateInbox

extension AppleSession {
  public func calendars(account: MailboxScope.Account) throws -> some CalendarOperations {
    try read { AppleCalendars(access: try vault.calendars(account: account.id)) }
  }
}

@MainActor private struct AppleCalendars: CalendarOperations {
  let access: CalendarAccess

  private func run<T>(_ work: () async throws -> T) async throws -> T {
    do { return try await work() } catch let failure as CalendarAccess.Failure {
      switch failure {
      case .authorizationRequired: throw CalendarFailure.signInRequired
      case .accountChanged: throw CalendarFailure.accountChanged
      case .removed: throw CalendarFailure.removed
      case .refused: throw CalendarFailure.refused
      case .unconfirmed: throw CalendarFailure.unconfirmed
      }
    } catch PrivateInboxError.conflict { throw CalendarFailure.conflict } catch {
      throw AppleSession.sessionFailure(error)
    }
  }

  func connections() async throws -> [CalendarConnection] {
    try await run {
      try await access.connections().map {
        CalendarConnection(
          id: $0.id, profile: $0.profile, address: $0.address, selected: Set($0.selected),
          needsSignIn: $0.authorizationNeeded)
      }
    }
  }

  func connect(profile: String, renewing: String?, suggesting address: String?) async throws
    -> String
  {
    try await run {
      try await access.connect(profile: profile, renewing: renewing, suggesting: address)
    }
  }

  func disconnect(_ connection: String) async throws {
    try await run { try await access.disconnect(connection) }
  }

  func select(_ calendars: Set<String>, connection: String) async throws {
    try await run { try await access.select(calendars.sorted(), connection: connection) }
  }

  func calendars(_ connection: String, page: String?) async throws -> Data {
    try await run { try await access.calendars(connection, page: page) }
  }

  func events(_ calendar: PersonalCalendar.ID, in span: DateInterval, page: String?) async throws
    -> Data
  {
    try await run {
      try await access.events(
        calendar.connection, calendar: calendar.calendar, in: span, page: page)
    }
  }

  func add(_ body: Data, as event: CalendarEvent.ID, confirming: Bool) async throws -> Data {
    try await run {
      try await access.add(
        body, event: event.event, to: event.calendar.calendar,
        connection: event.calendar.connection, confirming: confirming)
    }
  }

  func cache() async throws -> StoredPreferences { try await run { try await access.cache() } }

  func saveCache(_ document: String, expected: Int) async throws -> Int {
    try await run { try await access.saveCache(document, expected: expected) }
  }
}
