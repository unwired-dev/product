import Foundation

// A Google account's separate permission to read calendars in one Mail Profile. Google merges the
// permissions an account gave this app, so a mailbox credential can also carry calendar scopes and
// this one Gmail's. Only this record gives access to calendars, and it never opens mail.
struct CalendarGrant: Codable {
  // New for every connection, so nothing cached for a removed one is read again.
  let id: String
  let profile: String
  let subject: String
  var address: String
  var credential: Data
  // The only calendars whose events are read.
  var selected: [String]
  // Google refused the grant; nothing reaches it until the person signs in again.
  var authorizationNeeded: Bool?
}

/// The calendar grants of one account on this device. Credentials stay inside.
@MainActor public final class CalendarAccess {
  public struct Connection: Sendable {
    public let id: String
    public let profile: String
    public let address: String
    public let selected: [String]
    public let authorizationNeeded: Bool
  }

  public enum Failure: Error { case authorizationRequired, removed, accountChanged }

  private let store: RegistrationStore
  private let gate: RegistrationOperationGate
  private let account: String
  private let device: String

  init(store: RegistrationStore, gate: RegistrationOperationGate, account: String) throws {
    self.store = store
    self.gate = gate
    self.account = account
    guard let device = try store.load()?.product?.trustedDeviceId else {
      throw PrivateInboxError.mailboxInvalidated
    }
    self.device = device
    _ = try saved()
  }

  private func saved() throws -> SavedRegistration {
    guard let saved = try store.load(), let product = saved.product,
      product.productAccountId == account, product.trustedDeviceId == device,
      product.pending != true, saved.accountRemoval == nil,
      // A purge that failed can have left the registration of a removed device.
      store.removedDevice != device
    else { throw PrivateInboxError.mailboxInvalidated }
    return saved
  }

  private func grant(_ id: String) throws -> CalendarGrant {
    guard let grant = try saved().calendars?.first(where: { $0.id == id }) else {
      throw Failure.removed
    }
    return grant
  }

  private func update(_ id: String, _ change: (inout CalendarGrant) -> Void) throws {
    var saved = try saved()
    guard let index = saved.calendars?.firstIndex(where: { $0.id == id }) else {
      throw Failure.removed
    }
    change(&saved.calendars![index])
    try store.save(saved)
  }

  /// Every Mail Profile's connections.
  public func connections() async throws -> [Connection] {
    try await gate.perform {
      try (saved().calendars ?? []).map {
        Connection(
          id: $0.id, profile: $0.profile, address: $0.address, selected: $0.selected,
          authorizationNeeded: $0.authorizationNeeded == true)
      }
    }
  }

  /// Asks Google for calendar access only. A connection that needs its permission again keeps its
  /// account and its selection; a new one starts with the account's own calendar.
  public func connect(profile: String, renewing id: String? = nil, suggesting address: String?)
    async throws -> String
  {
    try await gate.perform {
      _ = try saved()
      let hint = try id.map { try grant($0).subject } ?? address
      let (identity, address) = try await gate.released {
        let identity = try await store.provider.signInCalendar(hint: hint)
        guard identity.scopes.isSuperset(of: RegistrationStore.calendarScopes) else {
          throw RegistrationError.declined
        }
        // The device can have been removed while Google asked.
        _ = try saved()
        let (status, data) = try await store.provider.gmail(
          identity.access, url: Self.url("users/me/calendarList/primary"), body: nil)
        guard status == 200 else { throw Self.failure(status, data) }
        struct Primary: Decodable { let id: String }
        return (identity, try JSONDecoder().decode(Primary.self, from: data).id)
      }
      try Task.checkCancellation()
      var saved = try saved()
      // The Profile can have been removed while Google asked.
      guard try !saved.removedProfiles().contains(profile) else { throw Failure.removed }
      var grants = saved.calendars ?? []
      let known = grants.firstIndex {
        id == nil ? $0.profile == profile && $0.subject == identity.subject : $0.id == id
      }
      if id != nil {
        guard let known else { throw Failure.removed }
        guard grants[known].subject == identity.subject else { throw Failure.accountChanged }
      }
      let connection: String
      if let known {
        grants[known].credential = identity.credential
        grants[known].address = address
        grants[known].authorizationNeeded = nil
        connection = grants[known].id
      } else {
        connection = UUID().uuidString
        grants.append(
          CalendarGrant(
            id: connection, profile: profile, subject: identity.subject, address: address,
            credential: identity.credential, selected: [address]))
      }
      saved.calendars = grants
      try store.save(saved)
      return connection
    }
  }

  /// Forgets the grant on this device. Google revokes an account's permissions together, so a
  /// revocation there would also end its Gmail access.
  public func disconnect(_ id: String) async throws {
    try await gate.perform {
      var saved = try saved()
      saved.calendars?.removeAll { $0.id == id }
      try store.save(saved)
    }
  }

  public func select(_ calendars: [String], connection id: String) async throws {
    try await gate.perform { try update(id) { $0.selected = calendars } }
  }

  /// One page of the calendars the account lists.
  public func calendars(_ id: String, page: String?) async throws -> Data {
    try await read(id, path: "users/me/calendarList", page: page, query: [:])
  }

  /// One page of a selected calendar's events that overlap a time span.
  public func events(_ id: String, calendar: String, in span: DateInterval, page: String?)
    async throws -> Data
  {
    try await read(
      id, path: "calendars/\(Self.component(calendar))/events", page: page,
      query: [
        "singleEvents": "true", "orderBy": "startTime", "maxResults": "2500",
        "timeMin": span.start.formatted(.iso8601), "timeMax": span.end.formatted(.iso8601),
      ], selected: calendar)
  }

  private func read(
    _ id: String, path: String, page: String?, query: [String: String], selected: String? = nil
  ) async throws -> Data {
    var query = query
    query["pageToken"] = page
    let url = Self.url(path, query)
    func current() throws -> CalendarGrant {
      let grant = try grant(id)
      if let selected, !grant.selected.contains(selected) { throw Failure.removed }
      guard grant.authorizationNeeded != true else { throw Failure.authorizationRequired }
      return grant
    }
    return try await gate.perform {
      var credential = try current().credential
      do {
        let renewed = try await gate.released {
          do { return try await store.provider.refresh(credential) } catch {
            // Google's token answer refuses a grant; any other failure can be retried.
            let refused = (error as NSError).domain == "org.openid.appauth.oauth_token"
            throw refused ? Failure.authorizationRequired : error
          }
        }
        // The person can have removed or unselected it meanwhile, before and after the request.
        let latest = try current()
        try Task.checkCancellation()
        guard renewed.subject == latest.subject else { throw RegistrationError.invalidIdentity }
        if latest.credential == credential, renewed.credential != credential {
          try update(id) { $0.credential = renewed.credential }
          credential = renewed.credential
        }
        let (status, data) = try await gate.released {
          try await store.provider.gmail(renewed.access, url: url, body: nil)
        }
        _ = try current()
        guard status == 200 else { throw Self.failure(status, data) }
        return data
      } catch Failure.authorizationRequired {
        if let grant = try? grant(id), grant.credential == credential {
          try update(id) { $0.authorizationNeeded = true }
        }
        throw Failure.authorizationRequired
      }
    }
  }

  /// The cached calendars and events, kept only on this device.
  public func cache() async throws -> (revision: Int, document: String?) {
    try await gate.perform {
      _ = try saved()
      return try await store.draftWork { try $0.openCalendarDocument(owner: $1) }.1
    }
  }

  public func saveCache(_ document: String, expected: Int) async throws -> Int {
    try await gate.perform {
      _ = try saved()
      return try await store.draftWork {
        try $0.commitCalendarDocument(owner: $1, expectedRevision: expected, document: document)
      }.1
    }
  }

  /// A mailbox as an open message knew it.
  public struct Mailbox: Sendable {
    let id: String
    let epoch: String?
    let generation: String
    let profile: String?

    public init(id: String, epoch: String?, generation: String, profile: String?) {
      self.id = id
      self.epoch = epoch
      self.generation = generation
      self.profile = profile
    }
  }

  /// The mailboxes of the Mail Profile that has this one. Throws once this one was removed,
  /// connected again or given to another Mail Profile.
  private func connections(beside mailbox: Mailbox) throws -> [MailboxConnection] {
    let saved = try saved()
    guard let connection = saved.connection(mailbox.id), connection.epoch == mailbox.epoch,
      store.mailboxGeneration(mailbox.id).uuidString == mailbox.generation,
      try store.profile(of: connection, saved: saved) == mailbox.profile
    else { throw PrivateInboxError.mailboxInvalidated }
    return try saved.connections.filter {
      try store.ownership(of: $0, saved: saved).profile == mailbox.profile
    }
  }

  /// What this device recorded of the events added from invitations, for each mailbox of the Mail
  /// Profile that has this one. `files` changes only when a mailbox and its records are removed,
  /// and `mail` whenever the mailbox or the Outbox was written, which have its responses.
  public func invitationEvents(beside mailbox: Mailbox) async throws
    -> [String: (files: UUID?, mail: [String], revision: Int, document: String?)]
  {
    try await gate.perform {
      let mailboxes = try connections(beside: mailbox).map {
        ($0.id, store.mailboxFiles(of: $0.id), $0.receipt.subject)
      }
      return try await store.draftWork { store, _ in
        try Dictionary(
          uniqueKeysWithValues: mailboxes.map { id, files, subject in
            let saved = try store.readInvitationEvents(connection: id, subject: subject)
            return (
              id,
              (files, try store.mailWrites(connection: id), saved.revision, saved.document)
            )
          })
      }.1
    }
  }

  /// Saves what the mailbox `id` recorded, which is `mailbox` or one beside it. Throws once it was
  /// removed, also when it was connected again since `files` was read.
  public func saveInvitationEvents(
    _ document: String, of id: String, files: UUID?, beside mailbox: Mailbox, expected: Int
  ) async throws -> Int {
    try await gate.perform {
      guard let receipt = try connections(beside: mailbox).first(where: { $0.id == id })?.receipt,
        store.mailboxFiles(of: id) == files
      else { throw PrivateInboxError.mailboxInvalidated }
      return try await store.draftWork { store, _ in
        try store.writeInvitationEvents(
          connection: id, address: receipt.address, subject: receipt.subject,
          expectedRevision: expected, document: document)
      }.1
    }
  }

  private static func component(_ value: String) -> String {
    value.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
  }

  private static func url(_ path: String, _ query: [String: String] = [:]) -> URL {
    let query = query.sorted { $0.key < $1.key }.map { $0.key + "=" + component($0.value) }
    return URL(
      string: "https://www.googleapis.com/calendar/v3/" + path
        + (query.isEmpty ? "" : "?" + query.joined(separator: "&")))!
  }

  // Only a refused token or a missing permission needs a sign-in. Any other answer is a failure of
  // Google's, not a lost connection.
  private static func failure(_ status: Int, _ data: Data) -> any Error {
    struct Answer: Decodable {
      struct Failure: Decodable {
        struct Reason: Decodable { let reason: String }
        let errors: [Reason]?
      }
      let error: Failure
    }
    let reasons = (try? JSONDecoder().decode(Answer.self, from: data))?.error.errors ?? []
    let refused = reasons.contains { $0.reason == "insufficientPermissions" }
    return status == 401 || (status == 403 && refused)
      ? Failure.authorizationRequired : RegistrationError.unavailable
  }
}

extension SessionVault {
  public func calendars(account: String) throws -> CalendarAccess {
    try CalendarAccess(store: store, gate: gate, account: account)
  }
}
