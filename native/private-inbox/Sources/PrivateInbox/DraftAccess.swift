import Foundation

// Unlike mailbox access, opening local Drafts does not need a live provider grant.
// Invalidate the handle on replacement, removal or a change to the Profile projection.
@MainActor public final class DraftAccess {
  public typealias Record = (id: String, version: Int, updatedAt: Double, draft: String?)
  private struct Owner: Equatable {
    let device: String
    let profiles: Data?
    let connections: [String: String?]

    @MainActor init(_ store: RegistrationStore, account: String) throws {
      let saved = try store.saved()
      guard let product = saved.product, product.productAccountId == account,
        product.pending != true, saved.accountRemoval == nil
      else { throw PrivateInboxError.mailboxInvalidated }
      device = product.trustedDeviceId
      profiles = saved.profiles
      connections = Dictionary(
        saved.connections.map { ($0.id, $0.epoch) }, uniquingKeysWith: { first, _ in first })
    }
  }

  private let store: RegistrationStore
  private let gate: RegistrationOperationGate
  private let account: String
  private let owner: Owner

  init(store: RegistrationStore, gate: RegistrationOperationGate, account: String) throws {
    self.store = store
    self.gate = gate
    self.account = account
    owner = try Owner(store, account: account)
  }

  public var isCurrent: Bool { (try? validate()) != nil }

  private func validate() throws {
    guard try Owner(store, account: account) == owner else {
      throw PrivateInboxError.mailboxInvalidated
    }
  }

  public func profile(_ connection: String) throws -> String {
    try validate()
    let saved = try store.saved()
    guard let mailbox = saved.connection(connection) else { return "default" }
    return try store.profile(of: mailbox, saved: saved)
  }

  private func local<T: Sendable>(
    _ work: @escaping @Sendable (PrivateInboxStore, String) throws -> T
  ) async throws -> T {
    try await gate.perform {
      try validate()
      let (_, result) = try await store.draftWork(work)
      try validate()
      return result
    }
  }

  public func read() async throws -> (revision: Int, document: String?) {
    try await local { try $0.openDraftDocument(owner: $1) }
  }

  #if os(macOS)
    public func sendingIdentities() throws -> [(
      profile: String, id: String, address: String, available: Bool, chosen: Bool
    )] {
      struct Choices: Decodable { let sending: [ProfileSendingRecord]? }
      try validate()
      let saved = try store.saved()
      let choices =
        try saved.profiles.flatMap { try JSONDecoder().decode(Choices.self, from: $0).sending }
        ?? []
      return try saved.connections.map { mailbox in
        let profile = try store.profile(of: mailbox, saved: saved)
        let identity = choices.first { $0.profile == profile }?.identity
        let address = mailbox.receipt.address
        let available =
          mailbox.authorizationNeeded != true
          && (mailbox.receipt.mailProvider != .imap || mailbox.smtp != nil)
        let chosen: Bool
        if let identity, identity.epoch == mailbox.epoch, identity.address == address {
          chosen =
            try store.publishedVault().ring.identifier("mailbox", mailbox.receipt.account)
            == identity.record
        } else {
          chosen = false
        }
        return (profile, mailbox.id, address, available, chosen)
      }
    }

    // AppKit may request the last place synchronously during termination.
    public func windowPlaces() throws -> (revision: Int, document: String?) {
      try validate()
      return try store.draftOwner().0.openWindowPlaceDocument(owner: account)
    }

    public func saveWindowPlaces(_ document: String, expected: Int) throws {
      try validate()
      _ = try store.draftOwner().0.commitWindowPlaceDocument(
        owner: account, expectedRevision: expected, document: document)
    }
  #endif

  public func unsubscribeRequests() async throws -> (revision: Int, document: String?) {
    try await local { try $0.openUnsubscribeRequestDocument(owner: $1) }
  }

  public func saveUnsubscribeRequests(_ document: String, expected: Int) async throws {
    _ = try await local {
      try $0.commitUnsubscribeRequestDocument(
        owner: $1, expectedRevision: expected, document: document)
    }
  }

  public func receivingAddress(connection: String, generation: String, epoch: String?) throws
    -> String
  {
    try validate()
    guard let mailbox = try store.saved().connection(connection), mailbox.epoch == epoch,
      store.mailboxGeneration(connection).uuidString == generation
    else { throw PrivateInboxError.mailboxInvalidated }
    return mailbox.receipt.address
  }

  public func oneClick(_ url: URL, connection: String, generation: String) async -> String {
    #if UNWIRED_REGISTRATION_MOCK || UNWIRED_ASSISTANCE_MOCK || UNWIRED_ASSISTANCE_QUALIFICATION
      return "failed"
    #else
      let budget = RemoteContentBudget(bytes: 1024 * 1024)
      let fetcher = RemoteContentFetcher(
        exchange: { [self] destination in
          guard await current(connection, generation: generation) else {
            throw RemoteContentError.unavailable
          }
          return try await RemoteTransport(budget: budget).exchange(destination)
        }, budget: budget)
      return await OneClickUnsubscribe(fetcher: fetcher).send(url).rawValue
    #endif
  }

  private func current(_ connection: String, generation: String) -> Bool {
    guard !Task.isCancelled, (try? validate()) != nil,
      (try? store.saved().connection(connection)) != nil
    else { return false }
    return store.mailboxGeneration(connection).uuidString == generation
  }

  public func reminders() async throws -> (revision: Int, document: String?) {
    try await local { try $0.openSendReminderDocument(owner: $1) }
  }

  public func notificationRules(
    connection: String, epoch: String, generation: String, profile: String
  )
    async throws -> (enabled: Bool, published: String?)
  {
    try validate()
    let saved = try store.saved()
    guard let mailbox = saved.connection(connection), mailbox.epoch == epoch,
      store.mailboxGeneration(connection).uuidString == generation,
      try store.profile(of: mailbox, saved: saved) == profile
    else { throw PrivateInboxError.mailboxInvalidated }
    return try await remote {
      try await $0.notificationRules(
        mailbox: mailbox, epoch: epoch, profile: profile, saved: saved.profiles)
    }
  }

  public func withNotificationAccess(_ work: () async throws -> Void) async throws {
    try await gate.perform {
      try validate()
      guard try store.draftOwner().0.isProtectedDataAvailable() else {
        throw PrivateInboxError.locked
      }
      try Task.checkCancellation()
      try await work()
    }
  }

  public func commit(
    _ document: String, expected: Int, keep: [String], consuming: String?,
    closingEmpty: (id: String, tokens: Set<String>)? = nil
  ) async throws -> Int {
    try await local {
      try $0.commitDraftDocument(
        owner: $1, expectedRevision: expected, document: document,
        keep: keep, consuming: consuming, closingEmpty: closingEmpty)
    }
  }

  public func recoveries() async throws -> [(id: String, document: String, token: String)] {
    try await local { try $0.openCheckpoints(owner: $1) }
  }

  public func journal(id: String, document: String, assets: [String]) async throws -> String {
    try await local {
      try $0.writeCheckpoint(owner: $1, id: id, document: document, assets: assets)
    }
  }

  public func forget(id: String, token: String) async throws {
    try await gate.perform {
      try validate()
      try await store.removeComposerRecovery(id: id, matching: token)
    }
  }

  public func pickedBytes(_ url: URL) async throws -> Data {
    try await local { _, _ in try RegistrationStore.pickedBytes(url) }
  }

  public func store(id: String, bytes: Data) async throws -> String {
    // The session durably records the placeholder first. Journal and document
    // references already protect the bytes, including across relaunch.
    try await local {
      try $0.importDraftAsset(owner: $1, id: id, bytes: bytes, pending: false, immutable: true)
        .digest
    }
  }

  public func bytes(id: String, digest: String) async throws -> Data {
    try await local { try $0.readDraftAsset(owner: $1, id: id, digest: digest) }
  }

  // Never hold registration across transport. Recheck the initiating device before
  // accepting a reply or processing a revocation, including for a lazy download.
  private func remote<T>(signedIn: Bool = true, _ work: (DraftSync) async throws -> T) async throws
    -> T
  {
    try await gate.perform {
      try validate()
      let sync = try store.draftSync(owner: account, signedIn: signedIn)
      do {
        let result = try await gate.released {
          try await store.requireNotRevoked(sync.product)
          try validate()
          return try await work(sync)
        }
        try validate()
        return result
      } catch {
        // A Profile change invalidates a successful read, never a revocation
        // of the initiating device. Do not purge a replacement registration.
        guard try Owner(store, account: account).device == owner.device else {
          throw PrivateInboxError.mailboxInvalidated
        }
        try await store.draftSyncFailure(owner: account, error: error)
        throw error
      }
    }
  }

  public func download(id: String, digest: String, size: Int) async throws -> Data {
    guard size >= 0 else { throw PrivateInboxError.invalidStore }
    let bytes = try await remote { try await $0.download(id: id, digest: digest, size: size) }
    try await local {
      _ = try $0.importDraftAsset(owner: $1, id: id, bytes: bytes, pending: false, immutable: true)
    }
    return bytes
  }

  public func upload(id: String, digest: String, size: Int) async throws {
    let data = try await bytes(id: id, digest: digest)
    guard data.count == size else { throw PrivateInboxError.invalidStore }
    try await remote { try await $0.upload(data, id: id, digest: digest) }
  }

  public func pull(known: [String]) async throws -> (records: [Record], unreadable: [String]) {
    try await remote { try await $0.readRecords(DraftRecord.self, known: known) }
  }

  public func push(id: String, version: Int, draft: String?, expected: Double?) async throws
    -> Double?
  {
    try await remote {
      try await $0.writeRecord(
        DraftRecord(id: id, version: version, draft: draft), expected: expected)
    }
  }
}

extension DraftAccess {
  public func sender(_ id: String) throws -> (
    address: String, epoch: String, generation: String, verified: Bool, refused: Bool,
    provider: MailProvider
  )? {
    try validate()
    guard let mailbox = try store.saved().connection(id) else { return nil }
    guard mailbox.receipt.mailProvider != .imap || mailbox.smtp != nil else { return nil }
    return (
      mailbox.receipt.address, mailbox.epoch ?? "legacy", store.mailboxGeneration(id).uuidString,
      store.verifiedMailboxes.contains(id), mailbox.authorizationNeeded == true,
      mailbox.receipt.mailProvider
    )
  }

  private func verified(_ connection: String, generation: String, provider: MailProvider? = nil)
    throws -> String
  {
    guard let sender = try sender(connection), sender.generation == generation, sender.verified,
      !sender.refused,
      provider == nil || sender.provider == provider
    else { throw PrivateInboxError.mailboxInvalidated }
    return sender.address
  }

  public func claim(_ id: String, connection: String, generation: String) async throws -> Bool {
    try await remote(signedIn: false) { sync in
      _ = try verified(connection, generation: generation)
      let reply = try await sync.claimDelivery(draft: id)
      guard reply["owner"] as? String == account, let claimed = reply["claimed"] as? Bool
      else { throw RegistrationError.unavailable }
      return claimed
    }
  }

  public enum Segment {
    case text(String)
    case asset(id: String, digest: String)
  }

  private func values(_ segments: [Segment]) -> [Any] {
    segments.map { segment in
      switch segment {
      case .text(let text): return ["text": text]
      case .asset(let id, let digest): return ["asset": ["id": id, "digest": digest]]
      }
    }
  }

  public func submit(
    _ segments: [Segment], thread: String?, connection: String, generation: String,
    permitted: @escaping @MainActor () -> Bool
  ) async throws -> (status: Int, body: String) {
    try await gate.perform {
      let address = try verified(connection, generation: generation, provider: .gmail)
      guard permitted() else { throw RegistrationError.unavailable }
      // gmailSend checks trust before and after renewal and permission at the
      // request boundary. Preserve an answer even if the scope has since closed.
      let reply = try await store.gmailSend(
        segments: values(segments), threadId: thread,
        connection: connection, address: address, generation: generation, permitted: permitted,
        gate: gate)
      guard let status = reply["status"] as? Int, let body = reply["body"] as? String
      else { throw PrivateInboxError.deliveryUnknown }
      return (status, body)
    }
  }

  public func sent(connection: String, generation: String, message: String?) async throws -> (
    status: Int, body: String
  ) {
    try await gate.perform {
      let address = try verified(connection, generation: generation, provider: .gmail)
      if message == nil {
        try await store.prepareMailbox(connection)
        _ = try verified(connection, generation: generation, provider: .gmail)
      }
      let path: String, query: [URLQueryItem]
      if let message {
        guard message.wholeMatch(of: #/[a-zA-Z0-9]{1,100}/#) != nil else {
          throw PrivateInboxError.invalidStore
        }
        path = "messages/" + message
        query = [
          URLQueryItem(name: "format", value: "metadata"),
          URLQueryItem(name: "metadataHeaders", value: "Content-Type"),
        ]
      } else {
        path = "messages"
        query = [
          URLQueryItem(name: "labelIds", value: "SENT"),
          URLQueryItem(name: "maxResults", value: "20"),
        ]
      }
      let reply = try await store.gmail(
        path: path, query: query, connection: connection,
        address: address, generation: generation, gate: gate)
      _ = try verified(connection, generation: generation, provider: .gmail)
      guard let status = reply["status"] as? Int, let body = reply["body"] as? String
      else { throw RegistrationError.unavailable }
      return (status, body)
    }
  }
}

extension DraftAccess {
  public typealias GraphFile = (
    id: String, digest: String, name: String, type: String, contentId: String?
  )

  public enum GraphDelivery {
    case send([Segment], prepared: String?)
    case prepare([Segment], String, [GraphFile])
    case discard(String)
    case sent(String)
  }

  public func graph(
    _ request: GraphDelivery, connection: String, generation: String,
    permitted: @escaping @MainActor () -> Bool = { false }
  ) async throws -> (status: Int, body: String) {
    try await gate.perform {
      let address = try verified(connection, generation: generation, provider: .microsoftGraph)
      let reply: [String: Any]
      switch request {
      case .send(let segments, let prepared):
        guard permitted() else { throw RegistrationError.unavailable }
        if let draft = prepared {
          reply = try await store.graphSendDraft(
            draft: draft, connection: connection,
            address: address, generation: generation, permitted: permitted, gate: gate)
        } else {
          reply = try await store.graphSend(
            segments: values(segments), connection: connection,
            address: address, generation: generation, permitted: permitted, gate: gate)
        }
      case .prepare(let segments, let messageId, let files):
        let attachments: [Any] = files.map { file in
          var item: [String: Any] = [
            "asset": ["id": file.id, "digest": file.digest],
            "name": file.name, "type": file.type,
          ]
          item["contentId"] = file.contentId
          return item
        }
        reply = try await store.graphPrepare(
          segments: values(segments), messageId: messageId,
          files: attachments, connection: connection, address: address, generation: generation)
      case .discard(let messageId):
        reply = try await store.graphDiscard(
          messageId: messageId, connection: connection,
          address: address, generation: generation)
      case .sent(let url):
        try await store.prepareMailbox(connection)
        _ = try verified(connection, generation: generation, provider: .microsoftGraph)
        reply = try await store.graph(
          url: url, connection: connection, address: address,
          generation: generation, gate: gate)
        _ = try verified(connection, generation: generation, provider: .microsoftGraph)
      }
      // Never discard a handoff answer when the mailbox changes mid-flight.
      guard let status = reply["status"] as? Int, let body = reply["body"] as? String
      else { throw PrivateInboxError.deliveryUnknown }
      if status == 401 || status == 403,
        (try? verified(connection, generation: generation, provider: .microsoftGraph)) == address
      {
        try? store.markMailbox(connection, access: "authorization")
      }
      return (status, body)
    }
  }
}

extension DraftAccess {
  // Reuse the local account handle so device, assignment and connection changes retire consent reads.
  public func assistanceEnabled(profile: String, connection: String?, generation: String?) throws
    -> Bool
  {
    try validate()
    if let connection {
      guard try store.saved().connection(connection) != nil,
        store.mailboxGeneration(connection).uuidString == generation,
        try self.profile(connection) == profile
      else { throw PrivateInboxError.mailboxInvalidated }
    }
    let choice = try store.mailAssistance()
    return choice["owner"] as? String == account
      && (choice["profiles"] as? [String])?.contains(profile) == true
  }

  public func saveAssistance(enabling profile: String?, withdrawing: Set<String>) throws {
    try validate()
    let choice = try store.mailAssistance()
    guard choice["owner"] as? String == account, var profiles = choice["profiles"] as? [String],
      var cloud = choice["privateCloud"] as? [String]
    else { throw PrivateInboxError.mailboxInvalidated }
    profiles.removeAll { withdrawing.contains($0) }
    cloud.removeAll { withdrawing.contains($0) }
    if let profile, !profiles.contains(profile) { profiles.append(profile) }
    _ = try store.setMailAssistance(owner: account, profiles: profiles, privateCloud: cloud)
  }
}

extension DraftAccess {
  public func imap(connection: String, generation: String) throws -> GmailMailboxAccess {
    _ = try verified(connection, generation: generation, provider: .imap)
    return try GmailMailboxAccess(
      store: store, gate: gate, account: account, connection: connection, provider: .imap)
  }

  public func smtp(
    _ segments: [Segment], recipients: [String], connection: String, generation: String,
    permitted: @escaping @MainActor () -> Bool
  ) async throws {
    try await gate.perform {
      let address = try verified(connection, generation: generation, provider: .imap)
      do {
        _ = try await store.imapSend(
          segments: values(segments), recipients: recipients,
          connection: connection, address: address, generation: generation, permitted: permitted)
      } catch SmtpFailure.authentication {
        throw RegistrationError.gmailUnavailable
      } catch SmtpFailure.rejected { throw Refusal.rejected }
    }
  }

  public enum Refusal: Error { case rejected }

  public func append(
    _ segments: [Segment], folder: String, session: String, connection: String, generation: String,
    permitted: @escaping @MainActor () -> Bool
  ) async throws {
    try await gate.perform {
      let address = try verified(connection, generation: generation, provider: .imap)
      _ = try await store.imapAppend(
        connection: connection, address: address, generation: generation,
        session: session, folder: folder, segments: values(segments), permitted: permitted)
    }
  }
}

// These documents share Drafts' account, Profile-generation check and offline access rules.
extension DraftAccess {
  public enum Collection: Sendable { case searches, pins }

  public func open(_ file: Collection) async throws -> (revision: Int, document: String?) {
    try await local { cache, owner in
      switch file {
      case .searches: try cache.openSavedSearchDocument(owner: owner)
      case .pins: try cache.openPinDocument(owner: owner)
      }
    }
  }

  public func save(_ file: Collection, document: String, expected: Int) async throws -> Int {
    try await local { cache, owner in
      switch file {
      case .searches:
        try cache.commitSavedSearchDocument(
          owner: owner, expectedRevision: expected, document: document)
      case .pins:
        try cache.commitPinDocument(owner: owner, expectedRevision: expected, document: document)
      }
    }
  }

  public func pull(_ file: Collection, known: [String]) async throws -> (
    records: [Record], unreadable: [String]
  ) {
    try await remote { sync in
      switch file {
      case .searches: try await sync.readRecords(SavedSearchRecord.self, known: known)
      case .pins: try await sync.readRecords(PinsRecord.self, known: known)
      }
    }
  }

  public func push(_ file: Collection, id: String, version: Int, content: String, expected: Double?)
    async throws -> Double?
  {
    try await remote { sync in
      switch file {
      case .searches:
        try await sync.writeRecord(
          SavedSearchRecord(id: id, version: version, content: content), expected: expected)
      case .pins:
        try await sync.writeRecord(
          PinsRecord(id: id, version: version, content: content), expected: expected)
      }
    }
  }
}
