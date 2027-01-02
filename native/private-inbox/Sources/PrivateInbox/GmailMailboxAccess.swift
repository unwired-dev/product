import Foundation

public struct MailboxSnapshot: Sendable {
  public let revision: Int
  public let document: String?
  public let cacheOnly: Bool
  let address: String
  let generation: String
  let owner: String

  var bridgeValue: [String: Any] {
    var value: [String: Any] = [
      "revision": revision, "address": address, "document": document ?? NSNull(),
      "generation": generation, "owner": owner,
    ]
    if cacheOnly { value["availability"] = "retry" }
    return value
  }
}

// Issued inside the vault for one registered connection. A caller cannot supply a credential,
// change the owner of the handle, or turn a cached authorization into provider access.
@MainActor public final class GmailMailboxAccess {
  public enum AuthorizationFailure: Error {
    case grantRefused, deviceRevoked
  }

  /// Gmail's answer to a source download it refused, which can name a usage limit.
  public struct SourceRefusal: Error {
    public let status: Int
    public let body: String
  }

  private let store: RegistrationStore
  private let gate: RegistrationOperationGate
  public let connection: String
  /// Nil while the connection is quarantined. It then keeps its `assignment`.
  public var profile: String? { owner.profile }
  public var assignment: String { owner.assignment }
  public var imapChoices: [String: String] { owner.choices }
  public var account: String { owner.account }
  public var epoch: String? { owner.epoch }
  public var formerEpochs: [String] { owner.formerEpochs }
  public var generation: String { owner.generation }
  private let owner: Owner
  private let provider: MailProvider
  public let losses: AccessLosses
  public var isMicrosoft: Bool { provider == .microsoftGraph }
  public var isIMAP: Bool { provider == .imap }

  // Keep the Profile projection inside the vault. If it changes, the worker must obtain a
  // new handle after resolving the assignment, even when the connection itself survived.
  struct Owner: Equatable {
    let account: String
    let device: String
    let address: String
    let epoch: String?
    let formerEpochs: [String]
    let generation: String
    let assignment: String
    let profile: String?
    let profiles: Data?
    let choices: [String: String]

    @MainActor init(
      _ store: RegistrationStore, account: String, connection: String,
      provider: MailProvider = .gmail,
      matching expected: Owner? = nil
    ) throws {
      // A purge may have left no registration, and a locked device cannot read one.
      if let expected, store.removedDevice == expected.device {
        throw AuthorizationFailure.deviceRevoked
      }
      guard let saved = try store.load(), let product = saved.product,
        product.productAccountId == account
      else { throw PrivateInboxError.mailboxInvalidated }
      if store.removedDevice == product.trustedDeviceId { throw AuthorizationFailure.deviceRevoked }
      guard product.pending != true, saved.accountRemoval == nil,
        let mailbox = saved.connection(connection), mailbox.receipt.mailProvider == provider
      else { throw PrivateInboxError.mailboxInvalidated }
      self.account = account
      device = product.trustedDeviceId
      address = mailbox.receipt.address
      epoch = mailbox.epoch
      formerEpochs = mailbox.formerEpochs ?? []
      generation = store.mailboxGeneration(connection).uuidString
      (assignment, profile) = try store.ownership(of: mailbox, saved: saved)
      profiles = try saved.accessProfiles()
      choices = provider == .imap ? try store.imapChoices(for: mailbox, saved: saved) : [:]
      // Stale work must not start authorization recovery for a replacement connection.
      if let expected, self != expected { throw PrivateInboxError.mailboxInvalidated }
      guard mailbox.authorizationNeeded != true else { throw AuthorizationFailure.grantRefused }
      guard
        store.verifiedMailboxes.contains(connection)
          || store.cacheOnlyMailboxes.contains(connection)
      else { throw PrivateInboxError.mailboxInvalidated }
    }
  }

  init(
    store: RegistrationStore, gate: RegistrationOperationGate, account: String, connection: String,
    provider: MailProvider = .gmail
  ) throws {
    self.store = store
    self.gate = gate
    self.connection = connection
    self.provider = provider
    owner = try Owner(store, account: account, connection: connection, provider: provider)
    losses = store.accessLosses(of: connection)
    gate.failed = { [weak store] in store?.loseAccess(after: $0) }
  }

  private func validate() throws {
    do {
      _ = try Owner(
        store, account: account, connection: connection,
        provider: provider, matching: owner)
    } catch {
      store.loseAccess(to: connection, after: error)
      throw error
    }
  }

  /// Private Sync can give the connection to another Profile while a change has released the gate.
  private func owned() -> Bool { (try? validate()) != nil }

  /// A closed IMAP session also counts as invalidated, which tells nothing of the access.
  private func perform<Value>(
    preflight: Bool, inSession: Bool = false, _ work: () async throws -> Value
  ) async throws -> Value {
    do {
      return try await gate.perform {
        try Task.checkCancellation()
        try validate()
        if preflight {
          try await store.prepareMailbox(connection, gate: gate)
          try Task.checkCancellation()
          try validate()
        }
        let value = try await work()
        try validate()
        return value
      }
    } catch {
      if !inSession { store.loseAccess(to: connection, after: error) }
      // The purge may have failed, or another operation may have learned of the removal first.
      _ = owned()
      if store.removedDevice == owner.device { throw AuthorizationFailure.deviceRevoked }
      guard case RegistrationError.gmailUnavailable = error else { throw error }
      try validate()
      throw AuthorizationFailure.grantRefused
    }
  }

  /// Yields when this device loses the account, whichever operation found that out.
  public func revocations() -> AsyncStream<Void> { store.revocations(of: owner.device) }

  // The explicit cached snapshot must never trigger even a revocation query.
  // Keep the gate and local account, device, grant, generation and Profile
  // checks on both sides of each encrypted read.
  public func exportSnapshot() async throws -> (address: String, snapshot: MailboxSnapshot) {
    try await perform(preflight: false) {
      (owner.address, try await store.readMailbox(connection, requireOwner: true))
    }
  }

  public func exportBody(id: String) async throws -> String? {
    try await perform(preflight: false) { try await savedBody(id) }
  }

  public func exportStaging() throws -> URL {
    try validate()
    return try store.draftOwner().0.mailExportStaging
  }

  // Hold the same registration gate as replacement and account purge until
  // the export has been moved into place. Mail may have arrived since it
  // started, but every mailbox must still belong to the same account.
  public func publishExport(
    _ sources: [GmailMailboxAccess], move: @Sendable () throws -> Void
  ) async throws {
    try await gate.perform {
      guard !sources.isEmpty,
        sources.allSatisfy({
          $0.gate === gate && $0.store === store && $0.account == account
        })
      else { throw PrivateInboxError.mailboxInvalidated }
      for source in sources { try source.validate() }
      guard try store.draftOwner().0.isProtectedDataAvailable() else {
        throw PrivateInboxError.locked
      }
      try move()
    }
  }

  public func read() async throws -> MailboxSnapshot {
    try await perform(preflight: true) {
      try await store.readMailbox(connection, requireOwner: true)
    }
  }

  public func segment(_ name: String) async throws -> String {
    try await perform(preflight: false) {
      let value = try await store.openMailboxSegment(
        connection: connection, name: name, generation: generation)
      guard let document = value["document"] as? String else { throw PrivateInboxError.unavailable }
      return document
    }
  }

  public func commit(
    document: String, expectedRevision: Int, generation: String,
    history: (segments: [String: String], keep: Set<String>)? = nil
  ) async throws -> Int {
    guard generation == self.generation else { throw PrivateInboxError.mailboxInvalidated }
    return try await perform(preflight: true) {
      try await store.writeMailbox(
        connection: connection, address: owner.address, expectedRevision: expectedRevision,
        document: document, generation: generation, history: history, requireOwner: true
      ).revision
    }
  }

  /// The Product Account's Snoozes, which `DraftAccess` saves and synchronizes.
  public func snoozes() async throws -> (revision: Int, document: String?) {
    try await perform(preflight: false) {
      try await store.draftWork { try $0.openSnoozeDocument(owner: $1) }.1
    }
  }

  public func saveSnoozes(_ document: String, expected: Int) async throws -> Int {
    try await perform(preflight: false) {
      try await store.draftWork {
        try $0.commitSnoozeDocument(owner: $1, expectedRevision: expected, document: document)
      }.1
    }
  }

  public func categories() async throws -> (revision: Int, document: String?) {
    try await perform(preflight: false) {
      try await store.readCategories(
        connection: connection, address: owner.address, generation: generation)
    }
  }

  public func commitCategories(_ document: String, expectedRevision: Int) async throws -> Int {
    try await perform(preflight: false) {
      try await store.writeCategories(
        connection: connection, address: owner.address, generation: generation,
        expectedRevision: expectedRevision, document: document)
    }
  }

  // Convex learns neither the connection nor the message from a record's identifier. The epoch
  // keeps a mailbox that is added again apart from the records of its earlier connection.
  private func categoryRecord(_ message: String) -> String {
    [connection, owner.epoch ?? "legacy", message].joined(separator: "\n")
  }

  public func pullCategories(_ messages: [String]) async throws -> (
    records: [DraftAccess.Record], unreadable: [String]
  ) {
    let names = Dictionary(
      messages.map { (categoryRecord($0), $0) }, uniquingKeysWith: { first, _ in first })
    let pull = try await synchronized {
      try await $0.readRecords(MessageCategoriesRecord.self, exactly: Array(names.keys))
    }
    return (
      pull.records.compactMap { record in
        names[record.id].map { ($0, record.version, record.updatedAt, record.draft) }
      }, pull.unreadable.compactMap { names[$0] }
    )
  }

  public func pushCategories(
    _ content: String, message: String, version: Int, expected: Double?
  ) async throws -> Bool {
    let record = MessageCategoriesRecord(
      id: categoryRecord(message), version: version, content: content)
    return try await synchronized { try await $0.writeRecord(record, expected: expected) } != nil
  }

  // Private Sync runs without holding the registration gate, so mail work can continue. Until the
  // connection is published, another device's epoch can still replace this one.
  private func synchronized<Value>(_ work: (DraftSync) async throws -> Value) async throws -> Value
  {
    do {
      try validate()
      guard try store.load()?.connection(connection)?.published == true else {
        throw PrivateInboxError.unavailable
      }
      let value = try await DraftAccess(store: store, gate: gate, account: account).remote(work)
      try validate()
      return value
    } catch {
      // The purge may have failed, or another operation may have learned of the removal first.
      throw store.removedDevice == owner.device ? AuthorizationFailure.deviceRevoked : error
    }
  }

  public enum Request: Sendable {
    case profile, labels, search(String, pageToken: String?)
    case history(after: String)
    case list(label: String?, pageToken: String?)
    case metadata(message: String)
    case body(message: String, part: String?)
    case modify(message: String, add: [String], remove: [String])
    case importMessage(Data, labels: [String])
  }

  public func acceptedAliases() async throws -> [String] {
    guard provider == .gmail else { throw PrivateInboxError.mailboxInvalidated }
    return try await perform(preflight: true) {
      let aliases = try await store.acceptedAliases(
        connection: connection, address: owner.address,
        generation: generation, gate: gate)
      try Task.checkCancellation()
      return aliases
    }
  }

  public func request(_ request: Request) async throws -> (status: Int, body: String) {
    guard provider == .gmail else { throw PrivateInboxError.mailboxInvalidated }
    return try await perform(preflight: false) {
      let result: [String: Any]
      @MainActor func read(_ path: String, _ query: [URLQueryItem] = []) async throws -> [String:
        Any]
      {
        try await store.gmail(
          path: path, query: query, connection: connection, address: owner.address,
          generation: generation, gate: gate)
      }
      switch request {
      case .profile: result = try await read("profile")
      case .labels: result = try await read("labels")
      case .history(let id):
        guard id.wholeMatch(of: #/[0-9]+/#) != nil else { throw PrivateInboxError.unavailable }
        result = try await read(
          "history",
          [
            URLQueryItem(name: "startHistoryId", value: id),
            URLQueryItem(name: "maxResults", value: "100"),
          ])
      case .search(let text, let token):
        var query = [
          URLQueryItem(name: "q", value: text), URLQueryItem(name: "maxResults", value: "50"),
        ]
        if let token { query.append(URLQueryItem(name: "pageToken", value: token)) }
        result = try await read("messages", query)
      case .list(let label, let token):
        var query = [URLQueryItem]()
        if let label { query.append(URLQueryItem(name: "labelIds", value: label)) }
        query.append(URLQueryItem(name: "maxResults", value: label == nil ? "100" : "50"))
        if label == "SPAM" || label == "TRASH" {
          query.append(URLQueryItem(name: "includeSpamTrash", value: "true"))
        }
        if let token { query.append(URLQueryItem(name: "pageToken", value: token)) }
        result = try await read("messages", query)
      case .body(let message, let part):
        guard Self.validMessage(message) else { throw PrivateInboxError.unavailable }
        if let part {
          guard part.wholeMatch(of: #/[0-9A-Za-z_-]+/#) != nil else {
            throw PrivateInboxError.unavailable
          }
          result = try await read("messages/\(message)/attachments/\(part)")
        } else {
          result = try await read(
            "messages/\(message)", [URLQueryItem(name: "format", value: "full")])
        }
      case .metadata(let message):
        guard Self.validMessage(message) else { throw PrivateInboxError.unavailable }
        let headers = [
          "From", "Subject", "To", "Cc", "Bcc", "Content-Type", "List-Id", "Message-ID",
        ]
        result = try await read(
          "messages/\(message)",
          [URLQueryItem(name: "format", value: "metadata")]
            + headers.map { URLQueryItem(name: "metadataHeaders", value: $0) })
      case .modify(let message, let add, let remove):
        result = try await store.gmailModify(
          message: message, add: add, remove: remove,
          connection: connection, address: owner.address, generation: generation,
          permitted: owned, gate: gate)
      case .importMessage(let bytes, let labels):
        result = try await store.gmailImport(
          message: bytes, labels: labels, connection: connection, address: owner.address,
          generation: generation, permitted: owned, gate: gate)
      }
      guard let status = result["status"] as? Int, let body = result["body"] as? String else {
        throw PrivateInboxError.unavailable
      }
      if case .profile = request, status == 200 {
        struct Profile: Decodable { let emailAddress: String }
        let profile = try JSONDecoder().decode(Profile.self, from: Data(body.utf8))
        guard profile.emailAddress.lowercased() == owner.address.lowercased() else {
          throw PrivateInboxError.mailboxInvalidated
        }
      }
      return (status, body)
    }
  }

  private static func validMessage(_ id: String) -> Bool {
    id.wholeMatch(of: #/[0-9A-Za-z]+/#) != nil
  }
}

extension GmailMailboxAccess {
  public enum GraphRequest: Sendable {
    case read(String)
    case modify(String, read: Bool? = nil, folder: String? = nil, categories: [String]? = nil)
    case category([String: String])
    case importMIME(folder: String, message: Data)
  }

  // The connection's grant imports mail into its folders. A work or school account without it
  // asks Microsoft once this session, without a prompt; only an administrator can grant it.
  public func importsMIME() async -> Bool {
    guard isMicrosoft else { return false }
    return
      (try? await perform(preflight: false) {
        try await store.graphImports(connection: connection, address: owner.address, gate: gate)
      }) == true
  }

  public func graph(_ request: GraphRequest) async throws -> (status: Int, body: String) {
    guard isMicrosoft else { throw PrivateInboxError.mailboxInvalidated }
    return try await perform(preflight: false) {
      let result: [String: Any]
      switch request {
      case .read(let url):
        result = try await store.graph(
          url: url, connection: connection, address: owner.address,
          generation: generation, gate: gate)
      case .modify(let id, let read, let folder, let categories):
        result = try await store.graphModify(
          message: id, read: read, folder: folder, categories: categories,
          connection: connection, address: owner.address, generation: generation,
          permitted: owned, gate: gate)
      case .category(let change):
        result = try await store.graphChangeCategory(
          change: change, connection: connection,
          address: owner.address, generation: generation)
      case .importMIME(let folder, let message):
        result = try await store.graphImport(
          folder: folder, message: message, connection: connection, address: owner.address,
          generation: generation, permitted: owned, gate: gate)
      }
      guard let status = result["status"] as? Int, let body = result["body"] as? String else {
        throw PrivateInboxError.unavailable
      }
      return (status, body)
    }
  }

  // A message's original bytes: Gmail's raw format, or Microsoft's MIME through `$value`.
  public func source(id: String) async throws -> Data {
    if isMicrosoft {
      guard id.range(of: #"^[\w=-]{1,512}$"#, options: .regularExpression) != nil else {
        throw PrivateInboxError.mailboxInvalidated
      }
      return try await perform(preflight: false) {
        try await store.graphSource(
          message: id, connection: connection, address: owner.address, generation: generation,
          gate: gate)
      }
    }
    guard provider == .gmail, Self.validMessage(id) else {
      throw PrivateInboxError.mailboxInvalidated
    }
    return try await perform(preflight: false) {
      let source = GmailSource()
      let result = try await store.gmail(
        path: "messages/\(id)", query: [.init(name: "format", value: "raw")],
        connection: connection, address: owner.address, generation: generation, gate: gate,
        source: source)
      guard let status = result["status"] as? Int, let text = result["body"] as? String else {
        throw PrivateInboxError.unavailable
      }
      guard status == 200 else { throw SourceRefusal(status: status, body: text) }
      guard let bytes = source.bytes(id: id) else { throw PrivateInboxError.unavailable }
      return bytes
    }
  }

  public func save(name: String, bytes: Data, message: String, protecting files: Set<String>)
    async throws -> String
  {
    guard !isIMAP else { throw PrivateInboxError.mailboxInvalidated }
    var saved: String?
    do {
      return try await perform(preflight: false) {
        let connection = self.connection
        let protected = files.union(store.presentedAttachments.keys)
        let file = try await store.bodyWork(
          connection: connection, address: owner.address, generation: generation, verified: true,
          discard: { try $0.discardAttachment(connection: connection, file: $1) }
        ) { cache, _ in
          try cache.saveAttachment(
            connection: connection, name: name, bytes: bytes, protectedFiles: protected)
        }
        saved = file
        try Task.checkCancellation()
        store.presentedAttachments[file] = message
        return file
      }
    } catch {
      if let saved { try await discard(saved) }
      throw error
    }
  }

  public func exportURL(_ file: String) async throws -> URL {
    try await perform(preflight: true) {
      try await store.attachmentFile(
        connection: connection, address: owner.address, generation: generation, file: file)
    }
  }

  public func discard(_ file: String) async throws {
    try await store.discardAttachment(connection: connection, file: file)
  }
}

extension GmailMailboxAccess {
  private func savedBody(_ id: String) async throws -> String? {
    try await readBodies([id]).first ?? nil
  }

  private func readBodies(_ ids: [String]) async throws -> [String?] {
    let reply = try await store.readMessageBodies(
      connection: connection, address: owner.address,
      generation: generation, ids: ids)
    return (reply["documents"] as? [Any] ?? []).map { $0 as? String }
  }

  /// Which messages have a saved body. It asks about this device, so that `bodies` need not.
  public func savedBodies(_ ids: [String]) async throws -> Set<String> {
    try await perform(preflight: true) {
      let reply = try await store.listMessageBodies(
        connection: connection, address: owner.address, generation: generation, ids: ids)
      return Set(reply["stored"] as? [String] ?? [])
        .subtracting(reply["excluded"] as? [String] ?? [])
    }
  }

  /// Saved bodies, in `ids` order. Another operation, such as the list of a new search, waits for
  /// all of them.
  public func bodies(_ ids: [String]) async throws -> [String?] {
    try await perform(preflight: false) { try await readBodies(ids) }
  }

  public func body(id: String, readOnly: Bool = false) async throws -> String? {
    try await perform(preflight: true) {
      if readOnly { return try await savedBody(id) }
      return try await store.openMessageBody(
        connection: connection, address: owner.address,
        generation: generation, id: id)["document"] as? String
    }
  }

  /// False when the body does not fit. Bodies read ahead are saved one after another, so only the
  /// synchronization before them asks about this device. A recent body keeps the prefetched tier
  /// when someone opens it.
  @discardableResult
  public func cache(
    _ document: String, id: String, preflight: Bool, protectedIDs: [String], revision: Int
  ) async throws -> Bool {
    guard isMicrosoft || provider == .gmail else { throw PrivateInboxError.mailboxInvalidated }
    return try await perform(preflight: preflight) {
      try await store.commitMessageBody(
        connection: connection, address: owner.address,
        generation: generation, id: id,
        admission: [
          "document": document,
          "tier": protectedIDs.contains(id) ? "prefetched" : "opened",
          "protectedIds": protectedIDs, "expectedRevision": Double(revision),
        ])["admitted"] as? Bool == true
    }
  }
}

extension GmailMailboxAccess {
  public enum IMAPFailure: Error { case missingFolder, rejected }

  public enum IMAPRequest: Sendable {
    case open, capabilities, list
    case examine(String), select(String)
    case newest(Int, Int), from(UInt32), envelopes([UInt32]), flags([UInt32])
    case search(String, String, [(key: String, value: String)], below: UInt32?)
    case sent(String, String), idle(String, Int)
    case mark(UInt32, String, Bool)
    case move(UInt32, String, String), copy(UInt32, String, String), expunge(UInt32), receipt(
      String)
    case history(String, UInt32, UInt32?, [UInt32])
    case append(String, Data, [String], Date?)
  }

  // Only one queue head can be in flight per connection. Hold its answer before
  // handle revalidation, without granting a stale worker access to the mailbox.
  struct MoveReply {
    let generation, assignment, intent: String
    let copied: Bool
    let mapping: ImapCopy?
  }

  private func remember(_ intent: String, copied: Bool) -> @MainActor (ImapCopy?) -> Void {
    { [self] mapping in
      guard store.mailboxGenerations[connection]?.uuidString == generation else { return }
      store.imapReplies[connection] = MoveReply(
        generation: generation, assignment: assignment,
        intent: intent, copied: copied, mapping: mapping)
    }
  }

  public func closeIMAP(_ session: String) {
    if isIMAP { store.imapClose(connection: connection, session: session) }
  }

  // Reuse the bounded bridge primitives, including their command and handle limits.
  // A watch must never hold the registration gate while waiting for the server.
  public func imap(_ request: IMAPRequest, session: String) async throws -> Data {
    guard isIMAP else { throw PrivateInboxError.mailboxInvalidated }
    var opened: String?
    do {
      return try await perform(preflight: false, inSession: true) {
        let data = try await withTaskCancellationHandler {
          try await gate.released {
            let value = try await command(request, session: session)
            opened = value["session"] as? String
            return try JSONSerialization.data(withJSONObject: value)
          }
        } onCancel: {
          Task { @MainActor in self.closeIMAP(session) }
        }
        switch request {
        case .move, .copy, .mark, .expunge, .append: break
        default: try Task.checkCancellation()
        }
        return data
      }
    } catch {
      if let opened { closeIMAP(opened) }
      switch error {
      case ImapFailure.changed:
        // EXAMINE can omit UIDVALIDITY. That does not prove a copied source is gone.
        if case .examine = request { throw PrivateInboxError.unavailable }
        throw IMAPFailure.missingFolder
      case ImapFailure.missing: throw IMAPFailure.missingFolder
      case ImapFailure.rejected, ImapFailure.unsupported: throw IMAPFailure.rejected
      default: throw error
      }
    }
  }

  private func command(_ request: IMAPRequest, session: String) async throws -> [String: Any] {
    let address = owner.address
    switch request {
    case .open:
      return try await store.imapOpen(
        connection: connection, address: address, generation: generation)
    case .history(let folder, let above, let below, let known):
      return try await store.imapHistory(
        connection: connection, address: address, generation: generation,
        request: .init(folder: folder, above: above, below: below, limit: 500, known: known))
    case .capabilities:
      return try await store.imapCapabilities(
        connection: connection, address: address, generation: generation, session: session)
    case .list:
      return try await store.imapListFolders(
        connection: connection, address: address, generation: generation, session: session)
    case .examine(let folder):
      return try await store.imapExamine(
        connection: connection, address: address, generation: generation, session: session,
        folder: folder)
    case .select(let folder):
      return try await store.imapSelect(
        connection: connection, address: address, generation: generation, session: session,
        folder: folder)
    case .from(let uid):
      return try await store.imapEnvelopes(
        connection: connection, address: address, generation: generation,
        session: session, read: .from(uid))
    case .newest(let count, let total):
      return try await store.imapEnvelopes(
        connection: connection, address: address, generation: generation,
        session: session, read: .newest(count: count, total: total))
    case .envelopes(let uids):
      return try await store.imapEnvelopes(
        connection: connection, address: address, generation: generation, session: session,
        read: .uids(uids))
    case .flags(let uids):
      return try await store.imapFlags(
        connection: connection, address: address, generation: generation, session: session,
        uids: uids)
    case .search(let folder, let text, let fields, let below):
      let keys = try fields.map { key, value in
        guard let field = ImapSearchField(field: key, value: value) else {
          throw RegistrationError.unavailable
        }
        return field
      }
      return try await store.imapSearch(
        connection: connection, address: address, generation: generation,
        session: session, folder: folder, for: .text(text, fields: keys), newest: 50,
        below: below)
    case .sent(let folder, let id):
      return try await store.imapSearch(
        connection: connection, address: address, generation: generation,
        session: session, folder: folder, for: .messageId(id), newest: 2)
    case .idle(let folder, let seconds):
      return try await store.imapIdle(
        connection: connection, address: address, generation: generation,
        session: session, folder: folder, seconds: seconds)
    case .mark(let uid, let flag, let set):
      guard let flag = ImapStoredFlag(rawValue: flag) else { throw RegistrationError.unavailable }
      return try await store.imapStore(
        connection: connection, address: address, generation: generation,
        session: session, uid: uid, flag: flag, set: set)
    case .receipt(let id):
      guard let reply = store.imapReplies[connection], reply.generation == generation,
        reply.assignment == assignment, reply.intent == id
      else { return [:] }
      var result = RegistrationStore.receiptReply(reply.mapping)
      result["copied"] = reply.copied
      return result
    case .move(let uid, let folder, let id):
      return try await store.imapMove(
        connection: connection, address: address, generation: generation,
        session: session, uid: uid, destination: folder, received: remember(id, copied: false))
    case .copy(let uid, let folder, let id):
      return try await store.imapCopy(
        connection: connection, address: address, generation: generation,
        session: session, uid: uid, destination: folder, received: remember(id, copied: true))
    case .expunge(let uid):
      return try await store.imapExpunge(
        connection: connection, address: address, generation: generation, session: session, uid: uid
      )
    case .append(let folder, let message, let flags, let date):
      let stored = try flags.map { name in
        guard let flag = ImapStoredFlag(rawValue: name) else { throw RegistrationError.unavailable }
        return flag
      }
      return try await store.imapAppendMoved(
        connection: connection, address: address, generation: generation, session: session,
        folder: folder, message: message, flags: stored, date: date,
        permitted: { (try? self.validate()) != nil })
    }
  }
}

extension GmailMailboxAccess {
  public func imapSource() throws -> IMAPMailboxAccess {
    guard isIMAP else { throw PrivateInboxError.mailboxInvalidated }
    try validate()
    return try IMAPMailboxAccess(store: store, gate: gate, account: account, connection: connection)
  }
}
