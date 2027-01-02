import Foundation
import MailDomain
import PrivateInbox

@MainActor public func saveMessagePDF(
  _ bytes: Data, _ subject: String,
  _ present: @MainActor (URL) async throws -> Bool
) async throws -> Bool {
  try await withMessagePDF(bytes, subject: subject, present: present)
}

@MainActor public func saveRecoveryKey(
  _ contents: String, named name: String, present: @MainActor (URL) async throws -> Bool
) async throws -> Bool {
  try await withRecoveryKeyFile(contents, named: name, present: present)
}

public struct AppleMailbox: GmailHistoryStore, GmailTransport, GraphTransport {
  private let access: GmailMailboxAccess
  private let losses: AccessLosses
  /// Without a Profile while the connection is quarantined.
  public let scope: MailboxScope
  public let assignment: String
  public let isMicrosoft: Bool
  public let isIMAP: Bool
  public let imapChoices: [String: String]
  public let formerEpochs: [String]

  @MainActor public init(_ access: GmailMailboxAccess) throws(MailboxFailure) {
    guard let connection = MailboxScope.Connection.ID(rawValue: access.connection) else {
      throw .unavailable
    }
    self.access = access
    losses = access.losses
    assignment = access.assignment
    isMicrosoft = access.isMicrosoft
    isIMAP = access.isIMAP
    imapChoices = access.imapChoices
    formerEpochs = access.formerEpochs
    scope = MailboxScope(
      account: access.account, connection: connection, epoch: access.epoch,
      generation: access.generation, profile: access.profile)
  }

  public func read() async throws(MailboxFailure) -> MailboxDocument {
    do { return document(try await access.read()) } catch { throw failure(error) }
  }

  public func readLocally() async throws(MailboxFailure) -> MailboxDocument {
    do { return document(try await access.exportSnapshot().snapshot) } catch {
      throw failure(error)
    }
  }

  private func document(_ value: MailboxSnapshot) -> MailboxDocument {
    MailboxDocument(
      revision: MailboxRevision(scope: scope, number: value.revision),
      document: value.document, cacheOnly: value.cacheOnly)
  }

  public func commit(document: String, expectedRevision: MailboxRevision)
    async throws(MailboxFailure)
    -> MailboxRevision
  {
    guard expectedRevision.scope == scope else { throw .invalidated }
    do {
      let number = try await access.commit(
        document: document, expectedRevision: expectedRevision.number,
        generation: expectedRevision.scope.generation)
      return MailboxRevision(scope: scope, number: number)
    } catch { throw failure(error) }
  }

  public func segment(_ name: String) async throws(MailboxFailure) -> String {
    do { return try await access.segment(name) } catch { throw failure(error) }
  }

  public func commit(
    document: String, expectedRevision: MailboxRevision,
    segments: [String: String], keep: Set<String>
  ) async throws(MailboxFailure) -> MailboxRevision {
    guard expectedRevision.scope == scope else { throw .invalidated }
    do {
      let number = try await access.commit(
        document: document, expectedRevision: expectedRevision.number,
        generation: scope.generation, history: (segments, keep))
      return MailboxRevision(scope: scope, number: number)
    } catch { throw failure(error) }
  }

  public func acceptedGmailAliases() async throws(MailboxFailure) -> [String] {
    do { return try await access.acceptedAliases() } catch { throw failure(error) }
  }

  public func request(_ request: GmailRequest) async throws(MailboxFailure) -> GmailReply {
    let operation: GmailMailboxAccess.Request
    switch request {
    case .search(let query, let token): operation = .search(query, pageToken: token)
    case .profile: operation = .profile
    case .labels: operation = .labels
    case .history(let id): operation = .history(after: id)
    case .list(let label, let token): operation = .list(label: label, pageToken: token)
    case .body(let message, let part):
      guard message.scope == scope else { throw .invalidated }
      operation = .body(message: message.id, part: part)
    case .metadata(let message):
      guard message.scope == scope else { throw .invalidated }
      operation = .metadata(message: message.id)
    case .modify(let message, let add, let remove):
      guard message.scope == scope else { throw .invalidated }
      operation = .modify(message: message.id, add: add, remove: remove)
    case .importMessage(let bytes, let labels): operation = .importMessage(bytes, labels: labels)
    }
    do {
      let reply = try await access.request(operation)
      return GmailReply(status: reply.status, body: reply.body)
    } catch { throw failure(error) }
  }
}

extension AppleMailbox: MailExportSource {
  func exportStaging() async throws -> URL {
    try await access.exportStaging()
  }

  func publishExport(_ sources: [any MailExportSource], move: @Sendable () throws -> Void)
    async throws
  {
    let sources = try sources.map { source in
      guard let mailbox = source as? AppleMailbox else { throw MailboxFailure.invalidated }
      return mailbox.access
    }
    do { try await access.publishExport(sources, move: move) } catch { throw failure(error) }
  }

  public func exportSnapshot() async throws -> (address: String, snapshot: MailboxDocument) {
    do {
      let (address, value) = try await access.exportSnapshot()
      return (address, document(value))
    } catch { throw failure(error) }
  }

  public func exportBody(id: String) async throws -> String? {
    do { return try await access.exportBody(id: id) } catch { throw failure(error) }
  }
}

func failure(_ error: any Error) -> MailboxFailure {
  switch error {
  case PrivateInboxError.locked: .locked
  case PrivateInboxError.conflict: .conflict
  case PrivateInboxError.mailboxInvalidated: .invalidated
  case GmailMailboxAccess.AuthorizationFailure.grantRefused: .authorizationRequired
  case GmailMailboxAccess.AuthorizationFailure.deviceRevoked: .deviceRevoked
  case let refusal as GmailMailboxAccess.SourceRefusal:
    GmailReply(status: refusal.status, body: refusal.body).gmailLimit ?? .unavailable
  case is CancellationError: .cancelled
  default: .unavailable
  }
}

extension AppleMailbox: AccessLossSource {
  public func onAccessLost(_ observer: @escaping @Sendable () -> Void) { losses.observe(observer) }
}

extension AppleMailbox: RevocationSource {
  public func revocations() -> AsyncStream<Void> { access.revocations() }
}

extension AppleMailbox: GmailSource, AttachmentExport {
  public func exportURL(_ file: String) async throws -> URL {
    do { return try await access.exportURL(file) } catch { throw failure(error) }
  }

  public func source(id: String) async throws -> Data {
    do { return try await access.source(id: id) } catch { throw failure(error) }
  }

  public func graph(_ request: GraphRequest) async throws(MailboxFailure) -> GmailReply {
    let operation: GmailMailboxAccess.GraphRequest
    switch request {
    case .read(let url): operation = .read(url)
    case .move(let id, let folder): operation = .modify(id, folder: folder)
    case .readState(let id, let read): operation = .modify(id, read: read)
    case .categories(let id, let names): operation = .modify(id, categories: names)
    case .createCategory(let name, let color):
      operation = .category(["displayName": name, "color": color])
    case .recolorCategory(let id, let color):
      operation = .category(["category": id, "color": color])
    case .deleteCategory(let id): operation = .category(["category": id])
    case .importMIME(let folder, let message):
      operation = .importMIME(folder: folder, message: message)
    }
    do {
      let reply = try await access.graph(operation)
      return GmailReply(status: reply.status, body: reply.body)
    } catch { throw failure(error) }
  }

  public func importsMIME() async -> Bool { await access.importsMIME() }

  public func save(name: String, bytes: Data, message: String, protecting files: Set<String>)
    async throws(MailboxFailure) -> String
  {
    do {
      return try await access.save(name: name, bytes: bytes, message: message, protecting: files)
    } catch { throw failure(error) }
  }

  public func discard(_ file: String) async throws(MailboxFailure) {
    do { try await access.discard(file) } catch { throw failure(error) }
  }
}

extension AppleMailbox: IMAPBodyCache {
  public func commit(
    document: String, expectedRevision: MailboxRevision,
    history: (segments: [String: String], keep: Set<String>)?, removing bodies: Set<String>
  ) async throws(MailboxFailure) -> MailboxRevision {
    guard expectedRevision.scope == scope else { throw .invalidated }
    do {
      let number = try await access.commit(
        document: document, expectedRevision: expectedRevision.number,
        generation: scope.generation, history: history, removing: bodies)
      return MailboxRevision(scope: scope, number: number)
    } catch { throw failure(error) }
  }

  public func body(id: String, readOnly: Bool) async throws(MailboxFailure) -> String? {
    do { return try await access.body(id: id, readOnly: readOnly) } catch { throw failure(error) }
  }

  public func savedBodies(_ ids: [String]) async throws(MailboxFailure) -> Set<String> {
    do { return try await access.savedBodies(ids) } catch { throw failure(error) }
  }

  public func bodies(_ ids: [String]) async throws(MailboxFailure) -> [String?] {
    do { return try await access.bodies(ids) } catch { throw failure(error) }
  }

  public func cache(
    _ document: String, id: String, preflight: Bool, protectedIDs: [String],
    revision: MailboxRevision
  ) async throws(MailboxFailure) -> Bool {
    guard revision.scope == scope else { throw .invalidated }
    do {
      return try await access.cache(
        document, id: id, preflight: preflight, protectedIDs: protectedIDs,
        revision: revision.number)
    } catch { throw failure(error) }
  }
}

extension AppleMailbox: SnoozeStore {
  public func snoozes() async throws(MailboxFailure) -> StoredPreferences {
    do { return try await access.snoozes() } catch { throw failure(error) }
  }

  public func saveSnoozes(_ document: String, expected: Int) async throws(MailboxFailure) -> Int {
    do { return try await access.saveSnoozes(document, expected: expected) } catch {
      throw failure(error)
    }
  }
}

extension AppleMailbox: CategorySync {
  public func pullCategories(_ messages: [String]) async throws -> (
    records: [CollectionRecord], unreadable: [String]
  ) {
    do {
      let pull = try await access.pullCategories(messages)
      return (pull.records.map { ($0.id, $0.version, $0.updatedAt, $0.draft) }, pull.unreadable)
    } catch { throw failure(error) }
  }

  public func pushCategories(_ content: String, message: String, over stored: CollectionRecord?)
    async throws -> Bool
  {
    do {
      return try await access.pushCategories(
        content, message: message, version: (stored?.version ?? 0) + 1,
        expected: stored?.updatedAt)
    } catch { throw failure(error) }
  }

  public func categories() async throws(MailboxFailure) -> (revision: Int, document: String?) {
    do { return try await access.categories() } catch { throw failure(error) }
  }

  public func commitCategories(_ document: String, expectedRevision: Int)
    async throws(MailboxFailure) -> Int
  {
    do {
      return try await access.commitCategories(document, expectedRevision: expectedRevision)
    } catch { throw failure(error) }
  }
}

extension AppleMailbox: IMAPTransport {
  public func closeIMAP(_ session: IMAPSession.ID) async {
    await access.closeIMAP(session.rawValue)
  }

  public func imap(_ request: IMAPRequest, session: IMAPSession.ID?) async throws -> Data {
    let operation: GmailMailboxAccess.IMAPRequest =
      switch request {
      case .open: .open
      case .capabilities: .capabilities
      case .list: .list
      case .examine(let folder): .examine(folder)
      case .select(let folder): .select(folder)
      case .from(let uid): .from(uid)
      case .newest(let count, let total): .newest(count, total)
      case .envelopes(let uids): .envelopes(uids)
      case .flags(let uids): .flags(uids)
      case .search(let folder, let text, let fields, let below):
        .search(folder, text, fields, below: below)
      case .sent(let folder, let id, let newest): .sent(folder, id, newest: newest)
      case .idle(let folder, let seconds): .idle(folder, seconds)
      case .mark(let uid, let flag, let set): .mark(uid, flag.rawValue, set)
      case .move(let uid, let to, let id): .move(uid, to, id)
      case .copy(let uid, let to, let id): .copy(uid, to, id)
      case .receipt(let id): .receipt(id)
      case .expunge(let uid): .expunge(uid)
      case .history(let folder, let above, let below, let known):
        .history(folder, above, below, known)
      case .append(let folder, let message, let flags, let date):
        .append(folder, message, flags.map(\.rawValue), date)
      }
    do {
      return try await access.imap(operation, session: session?.rawValue ?? "")
    } catch GmailMailboxAccess
      .IMAPFailure.missingFolder
    { throw IMAPFailure.missingFolder } catch GmailMailboxAccess.IMAPFailure.rejected {
      throw IMAPFailure.rejected
    } catch { throw failure(error) }
  }
}

extension AppleMailbox: IMAPBodyStore {
  @MainActor public func source() async throws -> any MessageSource {
    do { return try AppleMessageSource(access.imapSource()) } catch { throw failure(error) }
  }
}
