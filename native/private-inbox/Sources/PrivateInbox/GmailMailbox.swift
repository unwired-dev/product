import Foundation
import Synchronization

// Registration changes and mailbox access must not undo one another across suspension.
@MainActor public final class RegistrationOperationGate {
  private var active = false
  private(set) var waiting: [CheckedContinuation<Void, Never>] = []
  private var interrupting = 0
  private var deadline: ContinuousClock.Instant?
  private var answers = [UUID: AsyncStream<Void>.Continuation]()
  // Hears of each failed operation.
  var failed: ((any Error) -> Void)?
  public init() {}

  public func perform<Value>(_ operation: () async throws -> Value) async rethrows -> Value {
    await acquire()
    defer { release() }
    do { return try await operation() } catch {
      failed?(error)
      throw error
    }
  }

  // Inside `perform`: hands custody to the next operation while `work` waits, as for a provider's
  // answer, then queues to take it back, so a Draft save never waits behind a download. The caller
  // checks its state again afterwards.
  public func released<Value>(_ work: () async throws -> Value) async throws -> Value {
    release()
    let value: Value
    do {
      value = try await work()
    } catch {
      await acquire()
      throw error
    }
    await acquire()
    return value
  }

  func acquire() async {
    if active { await withCheckedContinuation { waiting.append($0) } } else { active = true }
  }

  func tryAcquire() -> Bool {
    guard !active else { return false }
    active = true
    return true
  }

  func release() {
    if waiting.isEmpty { active = false } else { waiting.removeFirst().resume() }
  }

  // Meanwhile no operation waits here for a provider: a mailbox's removal must not wait behind one
  // that does not answer.
  func interruptingProviders<Value>(_ work: () async throws -> Value) async rethrows -> Value {
    interrupting += 1
    for answer in answers.values { answer.finish() }
    defer { interrupting -= 1 }
    return try await work()
  }

  // Inside `perform`: all the providers' answers in `work` have to arrive before `deadline`.
  func answering<Value>(
    until deadline: ContinuousClock.Instant, _ work: () async throws -> Value
  ) async rethrows -> Value {
    self.deadline = deadline
    defer { self.deadline = nil }
    return try await work()
  }

  // Inside `perform`: a provider's answer, which the operation waits for without releasing custody.
  // An interrupted or overdue one counts as offline, and its late answer changes nothing. `work` can
  // outlive a removal, so it captures only the credential that it sends, never the registration.
  func answer<Value>(_ work: @escaping @MainActor () async throws -> Value) async throws -> Value {
    guard interrupting == 0 else { throw URLError(.timedOut) }
    let id = UUID()
    let (interrupted, interrupt) = AsyncStream.makeStream(of: Void.self)
    answers[id] = interrupt
    let overdue = deadline.map { deadline in
      Task {
        do { try await Task.sleep(until: deadline) } catch { return }
        interrupt.finish()
      }
    }
    defer {
      overdue?.cancel()
      answers[id] = nil
    }
    return try await limited(by: { for await _ in interrupted {} }, work)
  }
}

// Waits for `work` until `deadline` ends and then only cancels it, because a provider can keep a
// request, even a cancelled one, for longer than its caller may wait.
@MainActor func limited<Value>(
  by deadline: @escaping @MainActor () async -> Void,
  _ work: @escaping @MainActor () async throws -> Value
) async throws -> Value {
  let (ended, end) = AsyncStream.makeStream(of: Void.self)
  var result: Result<Value, any Error>?
  let task = Task {
    let answer: Result<Value, any Error>
    do { answer = .success(try await work()) } catch { answer = .failure(error) }
    result = result ?? answer
    end.finish()
  }
  let timer = Task {
    await deadline()
    result = result ?? .failure(URLError(.timedOut))
    end.finish()
  }
  defer {
    task.cancel()
    timer.cancel()
  }
  // A cancelled caller passes that on to `work` and still gets its answer.
  let first = Task { for await _ in ended {} }
  await withTaskCancellationHandler {
    await first.value
  } onCancel: {
    task.cancel()
  }
  guard let result else { throw CancellationError() }
  return try result.get()
}

// Gmail requests and the mailbox cache for TypeScript's Inbox synchronization. TypeScript chooses the
// Gmail resource and owns the cached document; the mailbox credential stays native.
extension RegistrationStore {
  // Only known transport failures permit reading the last verified mailbox's local cache.
  static func transientMailboxFailure(_ error: any Error) -> Bool {
    let value = error as NSError
    if value.domain == NSURLErrorDomain {
      return [
        URLError.notConnectedToInternet.rawValue, URLError.timedOut.rawValue,
        URLError.networkConnectionLost.rawValue, URLError.cannotFindHost.rawValue,
        URLError.cannotConnectToHost.rawValue,
      ].contains(value.code)
    }
    return value.domain == "org.openid.appauth.general" && [-5, -6].contains(value.code)
  }

  // The account this device still holds; a purged or removing one invalidates mailbox work.
  func mailboxAccount(_ id: String) throws -> ProductRegistrationReceipt {
    guard let saved = try load(), saved.accountRemoval == nil, let product = saved.product else {
      throw PrivateInboxError.mailboxInvalidated
    }
    _ = try connectedMailbox(id)
    return product
  }

  // A purge that failed keeps the registration of a device already known to be removed. A locked
  // device cannot read it, but saving another device's registration forgets the removal.
  private func requireNoKnownRemoval() throws {
    if try keepsRemovedDevice() { throw RegistrationError.revoked }
  }

  private func keepsRemovedDevice() throws -> Bool {
    guard let removedDevice else { return false }
    do {
      return try load()?.product?.trustedDeviceId == removedDevice
    } catch PrivateInboxError.locked {
      return true
    }
  }

  // Reports a confirmed removal even when its purge fails: the windows close on this answer, and
  // the session retries the purge while the registration stays.
  private func requireMailboxAccess(
    _ product: ProductRegistrationReceipt, gate: RegistrationOperationGate? = nil
  ) async throws {
    do {
      try await outside(gate) { try await requireNotRevoked(product) }
    } catch RegistrationError.revoked {
      // Another device may have been registered while the server answered.
      guard removedDevice == product.trustedDeviceId else {
        throw PrivateInboxError.mailboxInvalidated
      }
      // An earlier answer may have purged it, and a new sign-in saved its identity since. A locked
      // device cannot tell, so the session purges it later.
      if let saved = try? load(), saved.product?.trustedDeviceId == product.trustedDeviceId {
        try? await purge()
      }
      throw RegistrationError.revoked
    }
  }

  // Runs when a synchronization opens or commits the cache, not for each Gmail read, so the backend
  // sees no per-message activity. A failed revocation query permits offline cache access; a
  // positive rejection purges first and reports the removal, so the Inbox can hand over to the
  // account page's explanation instead of retrying an invalidated mailbox. Given the operation gate
  // it holds, the query releases it while the server answers, and a purge holds it again.
  func prepareMailbox(_ id: String, gate: RegistrationOperationGate? = nil) async throws {
    let generation = mailboxGeneration(id)
    try requireNoKnownRemoval()
    try await requireMailboxAccess(mailboxAccount(id), gate: gate)
    guard generation == mailboxGeneration(id) else { throw PrivateInboxError.mailboxInvalidated }
    _ = try mailboxAccount(id)
  }

  // Opens several connections' caches as `prepareMailbox` and `openMailbox` open one, behind one
  // revocation query for their shared account; each connection's failure stays its own.
  func openSavedMailboxes(_ ids: [String]) async throws -> [String: Result<
    [String: Any], any Error
  >] {
    let generations = Dictionary(ids.map { ($0, mailboxGeneration($0)) }) { first, _ in first }
    try requireNoKnownRemoval()
    guard let saved = try load(), saved.accountRemoval == nil, let product = saved.product else {
      throw PrivateInboxError.mailboxInvalidated
    }
    try await requireMailboxAccess(product)
    var opened: [String: Result<[String: Any], any Error>] = [:]
    for (id, generation) in generations {
      do {
        guard generation == mailboxGeneration(id) else {
          throw PrivateInboxError.mailboxInvalidated
        }
        opened[id] = .success(try await openMailbox(id))
      } catch {
        opened[id] = .failure(error)
      }
    }
    // Each open suspends, so an earlier one is published only while it is still current.
    let available = mailCache?.isProtectedDataAvailable() == true
    for (id, generation) in generations
    where !available || generation != mailboxGeneration(id) {
      if case .success = opened[id] {
        opened[id] = .failure(
          available ? PrivateInboxError.mailboxInvalidated : PrivateInboxError.locked)
      }
    }
    return opened
  }

  // Only reads of the connected mailbox's own resources reach the credential. A Thread is read only
  // as metadata, so no read returns the bodies of a whole Thread at once.
  static func gmailURL(path: String, query: [URLQueryItem]) throws -> URL {
    guard
      !path.hasPrefix("threads/")
        || (query.filter { $0.name == "format" }.map(\.value) == ["metadata"]
          && query.allSatisfy { ["format", "metadataHeaders"].contains($0.name) }),
      path.range(
        of: "^(profile|history|labels|settings/vacation|"
          + "messages(/[0-9A-Za-z]+(/attachments/[0-9A-Za-z_-]+)?)?|threads/[0-9A-Za-z]+)$",
        options: .regularExpression) != nil,
      var components = URLComponents(
        string: "https://gmail.googleapis.com/gmail/v1/users/me/" + path)
    else { throw RegistrationError.unavailable }
    components.queryItems = query.isEmpty ? nil : query
    // Foundation leaves `+` as is, which Google reads as a space, as in a search for `a+b@`.
    components.percentEncodedQuery = components.percentEncodedQuery?
      .replacing("+", with: "%2B")
    guard let url = components.url else { throw RegistrationError.unavailable }
    return url
  }

  // A connection that is gone or needs authorization again reaches no credential.
  func connectedMailbox(_ id: String) throws -> (Data, GmailRegistrationReceipt) {
    guard let saved = try load(), saved.accountRemoval == nil,
      let connection = saved.connection(id),
      connection.authorizationNeeded != true
    else { throw refused(id) }
    return (connection.credential, connection.receipt)
  }

  // Invalidates a connection's suspended work, then removes its cache.
  func forgetConnection(_ id: String) async throws {
    mailboxGenerations[id] = UUID()
    verifiedMailboxes.remove(id)
    cacheOnlyMailboxes.remove(id)
    loseAccess(to: id)
    try await removeMailboxCache(id)
  }

  // Provider waits of a request that holds the operation gate run outside it.
  func outside<Value>(_ gate: RegistrationOperationGate?, _ work: () async throws -> Value)
    async throws -> Value
  {
    guard let gate else { return try await work() }
    return try await gate.released(work)
  }

  // One Gmail read. Given the operation gate it holds, the read releases it while Google renews
  // its token and while Gmail answers. `progress` hears how many bytes of Gmail's answer arrived.
  // `source` takes a successful answer in place of the returned body.
  func gmail(
    path: String, query: [URLQueryItem], connection: String, address: String, generation: String,
    gate: RegistrationOperationGate? = nil, progress: (@Sendable (Int) -> Void)? = nil,
    source: GmailSource? = nil
  ) async throws -> [String: Any] {
    try await gmail(
      url: Self.gmailURL(path: path, query: query), body: nil, connection: connection,
      address: address, generation: generation, gate: gate, progress: progress, source: source)
  }

  // The mailbox's own addresses in an answer that names them: one, unless Gmail's answer is broken.
  private nonisolated static func primaryAddresses(in data: Data, of url: URL) -> [String]? {
    struct Answer: Decodable {
      struct Alias: Decodable {
        let sendAsEmail: String
        let isPrimary: Bool?
      }
      let emailAddress: String?
      let sendAs: [Alias]?
    }
    guard ["profile", "sendAs"].contains(url.lastPathComponent),
      let answer = try? JSONDecoder().decode(Answer.self, from: data)
    else { return nil }
    let primary = answer.sendAs?.filter { $0.isPrimary == true }.map(\.sendAsEmail)
    return (primary ?? answer.emailAddress.map { [$0] })?.map { $0.lowercased() }
  }

  // This read is native-only. Ask for the minimum fields, excluding signatures
  // and outbound relay settings, and keep the bridge's path allowlist unchanged.
  func acceptedAliases(
    connection: String, address: String, generation: String,
    gate: RegistrationOperationGate
  ) async throws -> [String] {
    struct Alias: Decodable {
      let sendAsEmail: String
      let isPrimary: Bool?
      let verificationStatus: String?
    }
    struct List: Decodable { let sendAs: [Alias] }
    guard
      let url = URL(
        string: "https://gmail.googleapis.com/gmail/v1/users/me/settings/sendAs"
          + "?fields=sendAs(sendAsEmail,isPrimary,verificationStatus)")
    else { throw RegistrationError.unavailable }
    let response = try await gmail(
      url: url, body: nil, method: "GET", connection: connection,
      address: address, generation: generation, gate: gate)
    guard let status = response["status"] as? Int, let body = response["body"] as? String else {
      throw RegistrationError.unavailable
    }
    let data = Data(body.utf8)
    if GmailTransport.refuses(status, data) {
      throw RegistrationError.gmailUnavailable
    }
    guard status == 200, let list = try? JSONDecoder().decode(List.self, from: data) else {
      throw RegistrationError.unavailable
    }
    let primary = list.sendAs.filter { $0.isPrimary == true }
    guard primary.count == 1, primary.first?.sendAsEmail.lowercased() == address.lowercased() else {
      throw PrivateInboxError.mailboxInvalidated
    }
    var seen = Set([address.lowercased()])
    return list.sendAs.compactMap { alias in
      guard alias.verificationStatus == "accepted", Self.envelopeAddress(alias.sendAsEmail),
        seen.insert(alias.sendAsEmail.lowercased()).inserted
      else { return nil }
      return alias.sendAsEmail
    }
  }

  // A message's label change. This file writes the body, so only label identifiers cross from
  // TypeScript. Given the operation gate it holds, the change releases it like a read, so the next
  // change is saved while Gmail answers. `permitted` then says whether its owner still has the
  // mailbox once the token has renewed.
  func gmailModify(
    message: String, add: [String], remove: [String], connection: String, address: String,
    generation: String, permitted: @escaping @MainActor () -> Bool = { true },
    gate: RegistrationOperationGate? = nil
  ) async throws -> [String: Any] {
    func valid(_ value: String, _ pattern: String) -> Bool {
      value.range(of: pattern, options: .regularExpression) != nil
    }
    guard valid(message, "^[0-9A-Za-z]+$"), add.count + remove.count <= 100,
      (add + remove).allSatisfy({ valid($0, "^[0-9A-Za-z_]{1,100}$") }),
      let url = URL(
        string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/\(message)/modify")
    else { throw RegistrationError.unavailable }
    let body = try JSONSerialization.data(withJSONObject: [
      "addLabelIds": add, "removeLabelIds": remove,
    ])
    return try await gmail(
      url: url, body: body, connection: connection, address: address, generation: generation,
      permitted: permitted, gate: gate)
  }

  // A message another connection moved here, imported byte for byte into the labels it arrives
  // under: its folder, and UNREAD or STARRED. Gmail's date comes from the Date header, its spam
  // classifier and Calendar never see it, and nothing is sent.
  func gmailImport(
    message: Data, labels: [String], connection: String, address: String, generation: String,
    permitted: @escaping @MainActor () -> Bool = { true }, gate: RegistrationOperationGate? = nil
  ) async throws -> [String: Any] {
    guard !message.isEmpty, message.count <= 40 * 1024 * 1024, (1...3).contains(labels.count),
      labels.allSatisfy({
        $0.range(of: "^[0-9A-Za-z_]{1,100}$", options: .regularExpression) != nil
      }),
      let url = URL(
        string: "https://gmail.googleapis.com/upload/gmail/v1/users/me/messages/import"
          + "?uploadType=multipart&internalDateSource=dateHeader&neverMarkSpam=true"
          + "&processForCalendar=false")
    else { throw RegistrationError.unavailable }
    let boundary = "unwired-upload-" + UUID().uuidString
    var body = Data(
      "--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
    body.append(try JSONSerialization.data(withJSONObject: ["labelIds": labels]))
    body.append(Data("\r\n--\(boundary)\r\nContent-Type: message/rfc822\r\n\r\n".utf8))
    body.append(message)
    body.append(Data("\r\n--\(boundary)--\r\n".utf8))
    return try await gmail(
      url: url, body: body, contentType: "multipart/related; boundary=" + boundary,
      connection: connection, address: address, generation: generation, permitted: permitted,
      gate: gate)
  }

  // A new user label that Gmail lists and shows on messages. This file writes the body, so only
  // the name crosses from TypeScript: up to 225 characters, not blank and without control
  // characters. Format characters, such as an emoji's zero-width joiner, stay allowed.
  func gmailCreateLabel(name: String, connection: String, address: String, generation: String)
    async throws -> [String: Any]
  {
    guard name.count <= 225, !name.trimmingCharacters(in: .whitespaces).isEmpty,
      name.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .control }),
      let url = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/labels")
    else { throw RegistrationError.unavailable }
    let body = try JSONSerialization.data(withJSONObject: [
      "name": name, "labelListVisibility": "labelShow", "messageListVisibility": "show",
    ])
    return try await gmail(
      url: url, body: body, connection: connection, address: address, generation: generation)
  }

  // The vacation responder TypeScript changed over the one Gmail stores, sent whole as
  // updateVacation replaces it. Only a JSON object of at most 1 MiB crosses.
  func gmailSaveVacation(
    vacation: [String: Any], connection: String, address: String, generation: String
  ) async throws -> [String: Any] {
    guard JSONSerialization.isValidJSONObject(vacation),
      let body = try? JSONSerialization.data(withJSONObject: vacation),
      body.count <= 1024 * 1024
    else { throw RegistrationError.unavailable }
    return try await gmail(
      url: Self.gmailURL(path: "settings/vacation", query: []), body: body, method: "PUT",
      connection: connection, address: address, generation: generation)
  }

  // Gmail's largest message through its messages.send upload.
  static let gmailMessageLimit = 35 * 1024 * 1024

  // A message TypeScript composed as ASCII text, with each named Draft Asset's verified bytes
  // inserted here as base64 lines, so an asset's bytes never cross the bridge.
  func outgoingMessage(
    segments: [Any], owner: String, limit: Int = RegistrationStore.gmailMessageLimit
  ) async throws -> Data {
    var message = Data()
    for segment in segments {
      let segment = segment as? [String: Any]
      if let text = segment?["text"] as? String, text.utf8.allSatisfy({ $0 < 0x80 }) {
        message.append(Data(text.utf8))
      } else if let asset = segment?["asset"] as? [String: Any],
        let id = asset["id"] as? String,
        id.range(of: "^[0-9a-z]{8,64}$", options: .regularExpression) != nil,
        let digest = asset["digest"] as? String,
        digest.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
      {
        let bytes: Data
        do {
          bytes = try await draftAssetBytes(owner: owner, id: id, digest: digest)
        } catch PrivateInboxError.invalidStore {
          // Bytes that no longer verify against their digest are not sent either.
          throw PrivateInboxError.attachmentMissing
        }
        message.append(
          bytes.base64EncodedData(options: [
            .lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed,
          ]))
      } else {
        throw RegistrationError.unavailable
      }
      guard message.count <= limit else { throw PrivateInboxError.tooLarge }
    }
    return message
  }

  // The one Gmail send. Any failure once the request starts may follow Gmail accepting the
  // message: deliveryUnknown.
  func gmailSend(
    segments: [Any], threadId: String?, connection: String, address: String, generation: String,
    permitted: @escaping @MainActor () -> Bool = { true }, gate: RegistrationOperationGate? = nil
  ) async throws -> [String: Any] {
    let owner = try mailboxAccount(connection).productAccountId
    guard
      threadId?.range(of: "^[0-9A-Za-z]{1,100}$", options: .regularExpression) != nil
        || threadId == nil
    else { throw RegistrationError.unavailable }
    let message = try await outgoingMessage(segments: segments, owner: owner)
    // Gmail's multipart upload: the thread to join, then the message.
    let boundary = "unwired-upload-" + UUID().uuidString
    var body = Data(
      "--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
    body.append(
      try JSONSerialization.data(withJSONObject: threadId.map { ["threadId": $0] } ?? [:]))
    body.append(Data("\r\n--\(boundary)\r\nContent-Type: message/rfc822\r\n\r\n".utf8))
    body.append(message)
    body.append(Data("\r\n--\(boundary)--\r\n".utf8))
    guard
      let url = URL(
        string:
          "https://gmail.googleapis.com/upload/gmail/v1/users/me/messages/send?uploadType=multipart"
      )
    else { throw RegistrationError.unavailable }
    return try await gmail(
      url: url, body: body, contentType: "multipart/related; boundary=" + boundary,
      connection: connection, address: address, generation: generation, sending: true,
      permitted: permitted, gate: gate)
  }

  // Resolves the HTTP status and body. A grant Google refuses to renew is gmailUnavailable, which
  // asks for authorization again; a renewal that cannot reach Google is unavailable, a retry.
  // While `sending`, a failure once the request starts is deliveryUnknown, and Gmail's answer is
  // returned whatever changed meanwhile, as the message may already be sent.
  private func gmail(
    url: URL, body: Data?, contentType: String = "application/json", method: String = "POST",
    connection id: String, address: String, generation expectedGeneration: String,
    sending: Bool = false, permitted: @escaping @MainActor () -> Bool = { true },
    gate: RegistrationOperationGate? = nil,
    progress: (@Sendable (Int) -> Void)? = nil, source: GmailSource? = nil
  ) async throws -> [String: Any] {
    let generation = mailboxGeneration(id)
    // Work from before a removal or another verification is stale, whatever the connection's
    // state now.
    guard generation.uuidString == expectedGeneration else {
      throw PrivateInboxError.mailboxInvalidated
    }
    _ = try mailboxAccount(id)
    guard verifiedMailboxes.contains(id) else { throw RegistrationError.unavailable }
    let mailbox = try connectedMailbox(id).1
    // A Microsoft token or an IMAP password never reaches Gmail.
    guard mailbox.mailProvider == .gmail else { throw RegistrationError.unavailable }
    guard mailbox.address == address, generation.uuidString == expectedGeneration else {
      throw PrivateInboxError.mailboxInvalidated
    }
    // Still this connection, verified, at the generation this request started in. A purge or
    // removal changes the generation first, so it reads as invalidated rather than refused.
    @MainActor func current() -> Bool {
      generation == mailboxGeneration(id) && verifiedMailboxes.contains(id)
        && (try? connectedMailbox(id))?.1.subject == mailbox.subject
    }
    // A mutation requires a current Trusted Device proof. Offline cache reads may use the
    // permissive preflight, but a failed proof must never authorize a provider write.
    if body != nil {
      let product = try mailboxAccount(id)
      try await requireTrustedDevice(product)
      guard current() else { throw PrivateInboxError.mailboxInvalidated }
    }
    let access = try await gmailAccess(id, subject: mailbox.subject, gate: gate, current: current)
    guard sending || permitted() else { throw PrivateInboxError.mailboxInvalidated }
    let status: Int
    let data: Data
    if sending {
      let product = try mailboxAccount(id)
      try await requireTrustedDevice(product)
      _ = try mailboxAccount(id)
      guard current() else { throw PrivateInboxError.mailboxInvalidated }
      guard permitted(), deliveryAllowed() else { throw RegistrationError.unavailable }
    }
    // A provider write releases the gate, so its owner can lose the mailbox until the request starts.
    let allowed: @MainActor @Sendable () -> Bool = { [self] in
      current() && permitted() && (!sending || deliveryAllowed())
    }
    do {
      let request = {
        try await self.mailReply(
          id,
          refuses: { status, data in
            guard status != 200 else {
              return data.flatMap { Self.primaryAddresses(in: $0, of: url) }
                .map { $0 != [address.lowercased()] } ?? false
            }
            return GmailTransport.refuses(status, data)
          }
        ) {
          try await GmailTransport.$progress.withValue(progress) {
            try await GmailTransport.$source.withValue(source) {
              try await self.provider.gmail(
                access, url: url, body: body, contentType: contentType, method: method)
            }
          }
        }
      }
      if body != nil {
        (status, data) = try await GmailTransport.$submissionAllowed.withValue(allowed) {
          try await outside(gate, request)
        }
      } else {
        (status, data) = try await outside(gate, request)
      }
    } catch RegistrationError.unavailable where sending {
      // It never left this device, so it is safe to try again.
      throw RegistrationError.unavailable
    } catch  where sending {
      throw PrivateInboxError.deliveryUnknown
    } catch RegistrationError.unavailable where body != nil && !allowed() {
      throw PrivateInboxError.mailboxInvalidated
    } catch is GmailRequestInterrupted {
      throw RegistrationError.unavailable
    }
    guard sending || current() else { throw PrivateInboxError.mailboxInvalidated }
    return ["status": status, "body": String(decoding: data, as: UTF8.self)]
  }

  // Renews the connection's access token. Separate, so that the request that follows, which can
  // outlive the connection, does not keep its saved credential.
  private func gmailAccess(
    _ id: String, subject: String, gate: RegistrationOperationGate?, current: () -> Bool
  ) async throws -> GoogleAccess {
    let credential = try connectedMailbox(id).0
    let identity: GoogleRegistrationIdentity
    do {
      identity = try await outside(gate) {
        try await self.renewedGoogle(id, credential: credential, subject: subject)
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch  where !current() {
      // The connection changed while its old credential renewed.
      throw PrivateInboxError.mailboxInvalidated
    } catch is RegistrationError {
      throw refused(id)
    } catch  where (error as NSError).domain == "org.openid.appauth.oauth_token" {
      throw refused(id)
    } catch {
      throw RegistrationError.unavailable
    }
    try Task.checkCancellation()
    guard current() else { throw PrivateInboxError.mailboxInvalidated }
    // Keep a renewed access token unless the connection changed while it was renewed.
    if identity.credential != credential, var latest = try load(),
      latest.connection(id)?.credential == credential
    {
      latest.update(id) { $0.credential = identity.credential }
      try save(latest)
    }
    return identity.access
  }

  func openMailbox(_ id: String) async throws -> [String: Any] {
    try await readMailbox(id, requireOwner: false).bridgeValue
  }

  func readMailbox(_ id: String, requireOwner: Bool) async throws -> MailboxSnapshot {
    let generation = mailboxGeneration(id)
    let owner = { [self] () throws -> (address: String, subject: String) in
      let mailbox = try connectedMailbox(id).1
      // A restore forgets access until it verifies the connection again; that is pending, not
      // refused.
      guard verifiedMailboxes.contains(id) || cacheOnlyMailboxes.contains(id),
        mailboxGeneration(id) == generation
      else { throw PrivateInboxError.mailboxInvalidated }
      return (mailbox.address, mailbox.subject)
    }
    let (revision, document, mailbox) = try await mailboxWork(owner: owner) { mailCache, mailbox in
      let cache = try mailCache.readMailboxDocument(
        connection: id, address: mailbox.address, subject: mailbox.subject,
        requireOwner: requireOwner)
      return (cache.revision, cache.document, mailbox)
    }
    return try mailboxSnapshot(
      id, address: mailbox.address, subject: mailbox.subject, generation: generation.uuidString,
      revision: revision, document: document)
  }

  private func mailboxSnapshot(
    _ id: String, address: String, subject: String, generation: String,
    revision: Int, document: String?
  ) throws -> MailboxSnapshot {
    let product = try mailboxAccount(id)
    let owner = [
      product.productAccountId, product.trustedDeviceId, subject,
      try load()?.connection(id)?.epoch ?? "legacy",
    ].joined(separator: "\n")
    return MailboxSnapshot(
      revision: revision, document: document, cacheOnly: !verifiedMailboxes.contains(id),
      address: address, generation: generation, owner: owner)
  }

  // A commit read for another mailbox or connection, or after removal began, changes nothing.
  func commitMailbox(
    connection id: String, address: String, expectedRevision: Int, document: String,
    generation: String, history: (segments: [String: String], keep: Set<String>)? = nil
  ) async throws
    -> [String: Any]
  {
    try await writeMailbox(
      connection: id, address: address, expectedRevision: expectedRevision, document: document,
      generation: generation, history: history, requireOwner: false
    ).bridgeValue
  }

  func writeMailbox(
    connection id: String, address: String, expectedRevision: Int, document: String,
    generation: String, history: (segments: [String: String], keep: Set<String>)?,
    removing: Set<String> = [], requireOwner: Bool
  ) async throws -> MailboxSnapshot {
    let owner = { [self] () throws -> String in
      guard mailboxGeneration(id).uuidString == generation else {
        throw PrivateInboxError.mailboxInvalidated
      }
      guard verifiedMailboxes.contains(id) else { throw RegistrationError.unavailable }
      let mailbox = try connectedMailbox(id).1
      guard mailbox.address == address else {
        throw PrivateInboxError.mailboxInvalidated
      }
      return mailbox.subject
    }
    let (revision, subject) = try await mailboxWork(owner: owner) { mailCache, subject in
      let revision = try mailCache.writeMailboxDocument(
        connection: id, address: address, subject: subject, expectedRevision: expectedRevision,
        document: document, history: history, removing: removing, requireOwner: requireOwner)
      return (revision, subject)
    }
    return try mailboxSnapshot(
      id, address: address, subject: subject, generation: generation, revision: revision,
      document: document)
  }

  // A history segment of the open mailbox, read as `openMailbox` reads its document.
  func openMailboxSegment(connection id: String, name: String, generation: String) async throws
    -> [String: Any]
  {
    let owner = { [self] () throws -> (address: String, subject: String) in
      guard verifiedMailboxes.contains(id) || cacheOnlyMailboxes.contains(id),
        mailboxGeneration(id).uuidString == generation
      else { throw PrivateInboxError.mailboxInvalidated }
      let mailbox = try connectedMailbox(id).1
      return (mailbox.address, mailbox.subject)
    }
    let document = try await mailboxWork(owner: owner) { mailCache, mailbox in
      try mailCache.openMailboxSegment(
        connection: id, address: mailbox.address, subject: mailbox.subject, name: name)
    }
    return ["document": document ?? NSNull()]
  }

  func readCategories(connection: String, address: String, generation: String) async throws
    -> (revision: Int, document: String?)
  {
    try await bodyWork(
      connection: connection, address: address, generation: generation, verified: false
    ) { try $0.readCategories(connection: connection, address: address, subject: $1) }
  }

  // A correction reaches no provider, so it is also saved while the mailbox is cache-only.
  func writeCategories(
    connection: String, address: String, generation: String, expectedRevision: Int, document: String
  ) async throws -> Int {
    try await bodyWork(
      connection: connection, address: address, generation: generation, verified: false
    ) {
      try $0.writeCategories(
        connection: connection, address: address, subject: $1, expectedRevision: expectedRevision,
        document: document)
    }
  }

  // The connection's Google account, when the caller's mailbox is still the open one. Saved
  // bodies open in cache-only mode; storing and pruning need the verified mailbox.
  private func bodyOwner(connection id: String, address: String, generation: String, verified: Bool)
    throws -> String
  {
    guard mailCache != nil else { throw RegistrationError.unavailable }
    let mailbox = try connectedMailbox(id).1
    let open = verifiedMailboxes.contains(id)
    guard open || cacheOnlyMailboxes.contains(id) else {
      throw PrivateInboxError.mailboxInvalidated
    }
    guard open || !verified else { throw RegistrationError.unavailable }
    guard mailbox.address == address, mailboxGeneration(id).uuidString == generation else {
      throw PrivateInboxError.mailboxInvalidated
    }
    return mailbox.subject
  }

  func bodyWork<Value: Sendable>(
    connection: String, address: String, generation: String, verified: Bool,
    discard: @escaping @Sendable (PrivateInboxStore, Value) throws -> Void = { _, _ in },
    _ work: @escaping @Sendable (PrivateInboxStore, String) throws -> Value
  ) async throws -> Value {
    try await mailboxWork(
      owner: {
        try bodyOwner(
          connection: connection, address: address, generation: generation, verified: verified)
      }, discard: discard, work)
  }

  // Reads, decrypts, encrypts and writes mailbox files off the main actor. The mailbox operation
  // gate keeps registration changes out until the work ends, protected data is checked here on
  // the main actor, and `owner` checks the caller's mailbox again before any result is published.
  private func mailboxWork<Owner: Sendable, Value: Sendable>(
    owner: () throws -> Owner,
    discard: @escaping @Sendable (PrivateInboxStore, Value) throws -> Void = { _, _ in },
    _ work: @escaping @Sendable (PrivateInboxStore, Owner) throws -> Value
  ) async throws -> Value {
    guard let mailCache else { throw RegistrationError.unavailable }
    let subject = try owner()
    guard mailCache.isProtectedDataAvailable() else { throw PrivateInboxError.locked }
    let value: Value
    do {
      value = try await mailCache.perform { try work($0, subject) }
    } catch {
      guard mailCache.isProtectedDataAvailable() else { throw PrivateInboxError.locked }
      throw error
    }
    do {
      guard mailCache.isProtectedDataAvailable() else { throw PrivateInboxError.locked }
      _ = try owner()
    } catch {
      do { try await mailCache.perform { try discard($0, value) } } catch {
        Self.logProductSyncFailure("Unacknowledged attachment cleanup failed", error)
      }
      throw error
    }
    return value
  }

  // Removing a cache can delete a large part of the body budget, so it runs off the main actor
  // while the caller keeps the operation gate: registration changes still wait for it to finish.
  func removeMailboxCache(_ id: String) async throws {
    mailboxFiles[id] = nil
    guard let mailCache else { return }
    let legacy = try load()?.legacyCacheConnection == id
    try await mailCache.perform { try $0.removeMailbox(connection: id, includingLegacy: legacy) }
  }

  // A failed file removal keeps its identifier, but never its credential or an open Inbox.
  func retryMailboxCleanup(_ saved: SavedRegistration) async throws -> SavedRegistration {
    var next = saved
    for id in saved.mailboxCacheRemovals ?? [] {
      do {
        try await forgetConnection(id)
      } catch {
        Self.logProductSyncFailure("Mailbox cache cleanup failed", error)
        continue
      }
      next.mailboxCacheRemovals?.removeAll { $0 == id }
      if next.legacyCacheConnection == id { next.legacyMailboxConnection = nil }
      if next.mailboxCacheRemovals?.isEmpty == true { next.mailboxCacheRemovals = nil }
      try save(next)
    }
    return next
  }

  func removeMailboxCaches() async throws {
    mailboxFiles = [:]
    guard let mailCache else { return }
    try await mailCache.perform { try $0.removeMailboxes() }
  }

  func openMessageBody(connection: String, address: String, generation: String, id: String)
    async throws -> [String: Any]
  {
    let readOnly = !verifiedMailboxes.contains(connection)
    let body = try await bodyWork(
      connection: connection, address: address, generation: generation, verified: false
    ) {
      try $0.openMessageBody(
        connection: connection, address: address, subject: $1, id: id, readOnly: readOnly)
    }
    return ["document": body ?? NSNull()]
  }

  // Saved bodies for search, in `ids` order: read only, so searching neither changes which bodies
  // eviction keeps nor discards an unreadable one. A search that has ended lets go of the mailbox
  // after the body that is being read.
  func readMessageBodies(connection: String, address: String, generation: String, ids: [String])
    async throws -> [String: Any]
  {
    let cancelled = Mutex(false)
    let bodies = try await withTaskCancellationHandler {
      try await bodyWork(
        connection: connection, address: address, generation: generation, verified: false
      ) { store, subject in
        try ids.map {
          guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
          return try store.openMessageBody(
            connection: connection, address: address, subject: subject, id: $0, readOnly: true)
        }
      }
    } onCancel: {
      cancelled.withLock { $0 = true }
    }
    return ["documents": bodies.map { $0 ?? NSNull() as Any }]
  }

  func commitMessageBody(
    connection: String, address: String, generation: String, id: String,
    admission: [String: Any]
  ) async throws -> [String: Any] {
    guard let document = admission["document"] as? String,
      let tier = (admission["tier"] as? String).flatMap(PrivateInboxStore.BodyTier.init(rawName:)),
      let protectedIds = admission["protectedIds"] as? [String]
    else { throw RegistrationError.unavailable }
    let expectedRevision: Int?
    if let value = admission["expectedRevision"] {
      guard let number = value as? Double, let revision = Int(exactly: number), revision >= 0 else {
        throw RegistrationError.unavailable
      }
      expectedRevision = revision
    } else {
      expectedRevision = nil
    }
    let admitted = try await bodyWork(
      connection: connection, address: address, generation: generation, verified: true
    ) {
      try $0.commitMessageBody(
        connection: connection, address: address, subject: $1, id: id, document: document,
        tier: tier, protectedIds: protectedIds, expectedRevision: expectedRevision)
    }
    return ["admitted": admitted]
  }

  func listMessageBodies(connection: String, address: String, generation: String, ids: [String])
    async throws -> [String: Any]
  {
    let listed = try await bodyWork(
      connection: connection, address: address, generation: generation, verified: false
    ) {
      try $0.listMessageBodies(connection: connection, address: address, subject: $1, ids: ids)
    }
    return ["stored": listed.stored, "excluded": listed.excluded]
  }

  func retainMessageBodies(
    connection: String, address: String, generation: String, expectedRevision: Int,
    ids: [String], protectedIds: [String]
  ) async throws -> [String: Any] {
    try await bodyWork(
      connection: connection, address: address, generation: generation, verified: true
    ) {
      try $0.retainMessageBodies(
        connection: connection, address: address, subject: $1,
        expectedRevision: expectedRevision, ids: ids, protectedIds: protectedIds)
    }
    return [:]
  }

  // Remote Message Content needs no Gmail access, so a saved mailbox may use it too; it still
  // belongs to the caller's current mailbox.
  func remoteContentOwner(connection: String, address: String, generation: String) throws {
    _ = try bodyOwner(
      connection: connection, address: address, generation: generation, verified: false)
  }

  func openRemoteContent(
    connection: String, address: String, generation: String, id: String, url: String
  ) async throws -> [String: Any] {
    guard let account = try load()?.product?.productAccountId else {
      throw RegistrationError.unavailable
    }
    let data = try await bodyWork(
      connection: connection, address: address, generation: generation, verified: false
    ) {
      try $0.openRemoteContent(
        account: account, connection: connection, address: address, subject: $1, id: id, url: url)
    }
    return ["data": data?.base64EncodedString() ?? NSNull()]
  }

  func touchRemoteContent(
    connection: String, address: String, generation: String, id: String, url: String
  ) async throws -> [String: Any] {
    guard let account = try load()?.product?.productAccountId else {
      throw RegistrationError.unavailable
    }
    try await bodyWork(
      connection: connection, address: address, generation: generation, verified: false
    ) {
      try $0.touchRemoteContent(
        account: account, connection: connection, address: address, subject: $1, id: id, url: url)
    }
    return [:]
  }

  func commitRemoteContent(
    connection: String, address: String, generation: String, id: String, url: String,
    admission: [String: Any]
  ) async throws -> [String: Any] {
    guard let encoded = admission["data"] as? String,
      let data = Data(base64Encoded: encoded),
      let pairs = admission["protected"] as? [[String]],
      pairs.allSatisfy({ $0.count == 3 }),
      let saved = try load(), let account = saved.product?.productAccountId
    else { throw RegistrationError.unavailable }
    let protected = try pairs.map { pair in
      guard let mailbox = saved.connection(pair[0]) else { throw RegistrationError.unavailable }
      return (
        connection: pair[0], address: mailbox.receipt.address, subject: mailbox.receipt.subject,
        id: pair[1], url: pair[2]
      )
    }
    let admitted = try await bodyWork(
      connection: connection, address: address, generation: generation, verified: false
    ) {
      try $0.commitRemoteContent(
        account: account, connection: connection, address: address, subject: $1, id: id, url: url,
        data: data,
        protected: protected)
    }
    return ["admitted": admitted]
  }

  func clearRemoteContent() async throws {
    guard let mailCache else { return }
    try await mailCache.perform { try $0.clearRemoteContent() }
  }
}

// Downloaded Attachments: bytes TypeScript verified come from the verified mailbox's Gmail, and
// only the current generation of a connection saves or presents its files.
extension RegistrationStore {
  func saveAttachment(
    connection: String, address: String, generation: String, name: String, data: String,
    size: Int, protectedFiles: Set<String> = []
  ) async throws -> [String: Any] {
    let file = try await bodyWork(
      connection: connection, address: address, generation: generation, verified: true,
      discard: { try $0.discardAttachment(connection: connection, file: $1) }
    ) { store, _ in
      try store.saveAttachment(
        connection: connection, name: name, data: data, size: size, protectedFiles: protectedFiles)
    }
    return ["file": file]
  }

  // Deleting is always allowed, including after a removal or another verification.
  func discardAttachment(connection: String, file: String) async throws {
    defer { presentedAttachments[file] = nil }
    guard let mailCache else { return }
    try await mailCache.perform { try $0.discardAttachment(connection: connection, file: file) }
  }

  func attachmentFile(connection: String, address: String, generation: String, file: String)
    async throws -> URL
  {
    let url = try await bodyWork(
      connection: connection, address: address, generation: generation, verified: false
    ) { store, _ in try store.attachmentFile(connection: connection, file: file) }
    guard let url else { throw PrivateInboxError.attachmentMissing }
    return url
  }
}

extension PrivateInboxStore.BodyTier {
  // TypeScript names tiers by their meaning; files carry the short suffix.
  init?(rawName: String) {
    switch rawName {
    case "opened": self = .opened
    case "prefetched": self = .prefetched
    case "excluded": self = .excluded
    default: return nil
    }
  }
}

// The production Gmail and Graph HTTP adapter. Its caller supplies only the native-held credential.
enum GmailTransport {
  // Only the upload inherits the originating execution and mailbox fences.
  @TaskLocal static var submissionAllowed: (@MainActor @Sendable () -> Bool)?
  // Given while a provider read runs, receives how many bytes of its response have arrived.
  @TaskLocal static var progress: (@Sendable (Int) -> Void)?
  // Given while a message's original source is read, takes a successful answer as it arrives. The
  // body returned with it is then empty.
  @TaskLocal static var source: GmailSource?
  // Hears the status of an answer whose text did not arrive in full.
  @TaskLocal static var cutOff: (@MainActor @Sendable (Int) -> Void)?

  static func send(
    token: String?, url: URL, body: Data?, session: URLSession,
    limit: Int = 40 * 1024 * 1024, contentType: String = "application/json",
    method: String = "POST", headers: [String: String] = [:]
  ) async throws -> (Int, Data) {
    var request = URLRequest(url: url)
    if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    if let body {
      request.httpMethod = method
      request.httpBody = body
      request.setValue(contentType, forHTTPHeaderField: "Content-Type")
    }
    request.timeoutInterval = 30
    do {
      return try await BoundedResponse.data(
        for: request, session: session, limit: limit, progress: Self.progress,
        source: Self.source, permitted: submissionAllowed)
    } catch is SubmissionDenied {
      throw RegistrationError.unavailable
    } catch {
      throw failure(error)
    }
  }

  // The address Gmail's profile names for a grant's access token, read without redirects and
  // bounded like every other Gmail read.
  static func profileAddress(token: String, session: URLSession) async throws -> String {
    var request = URLRequest(
      url: URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/profile")!)
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    request.timeoutInterval = 30
    let (status, data) = try await BoundedResponse.data(
      for: request, session: session, limit: 1024 * 1024)
    return try profileAddress(status: status, data: data)
  }

  // The address in the answer to the grant's profile probe. A 429, a 5xx or a 403 for one of
  // Gmail's usage limits is a transport failure, which keeps the saved Inbox open: authorizing Gmail
  // again cannot resolve it. Any other answer refuses the grant.
  static func profileAddress(status: Int, data: Data) throws -> String {
    if status == 429 || status >= 500 || (status == 403 && usageLimited(data)) {
      throw URLError(.cannotConnectToHost)
    }
    guard status == 200 else { throw RegistrationError.gmailUnavailable }
    struct Profile: Decodable { let emailAddress: String }
    return try JSONDecoder().decode(Profile.self, from: data).emailAddress
  }

  // Gmail's documented 403 usage limits, read as mailbox-read.ts reads them.
  static func usageLimited(_ data: Data) -> Bool {
    struct Answer: Decodable {
      struct Failure: Decodable {
        struct Reason: Decodable { let reason: String }
        let errors: [Reason]
      }
      let error: Failure
    }
    let reasons: Set = ["dailyLimitExceeded", "rateLimitExceeded", "userRateLimitExceeded"]
    guard let errors = try? JSONDecoder().decode(Answer.self, from: data).error.errors,
      !errors.isEmpty
    else { return false }
    return errors.allSatisfy { reasons.contains($0.reason) }
  }

  /// Whether Gmail refuses the mailbox. An answer that was cut off has no text.
  static func refuses(_ status: Int, _ data: Data?) -> Bool {
    status == 401 || (status == 403 && !(data.map(usageLimited) ?? false))
  }

  // Failures that prove the request never left this device: no connection, no host, or a secure
  // connection that was never established.
  static let unsent: Set<URLError.Code> = [
    .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
    .dataNotAllowed, .internationalRoamingOff, .callIsActive, .secureConnectionFailed,
    .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
    .serverCertificateHasUnknownRoot, .appTransportSecurityRequiresSecureConnection,
  ]

  // A request that never left this device is unavailable, a retry; any other failure may follow
  // Gmail receiving it, which only a write must tell apart.
  static func failure(_ error: any Error) -> any Error {
    if let error = error as? URLError, error.code == .cancelled {
      return CancellationError()
    }
    if error is CancellationError {
      return error
    }
    if let error = error as? URLError, unsent.contains(error.code) {
      return RegistrationError.unavailable
    }
    return GmailRequestInterrupted()
  }
}

// A Gmail request that failed after it may have reached Gmail.
struct GmailRequestInterrupted: Error {}
private struct SubmissionDenied: Error {}

// One response's status and body, refused once it exceeds the limit, whether its length is
// declared or streamed. `progress` hears a successful answer's bytes received so far, at most
// every 100 ms. A successful answer goes to `source` instead, when given, under that source's limit.
// `lock` guards every `var`.
final class BoundedResponse: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let limit: Int
  private let progress: (@Sendable (Int) -> Void)?
  private let source: GmailSource?
  private let lock = NSLock()
  private var status: Int?
  private var received = 0
  private var data = Data()
  private var overflow = false
  private var reported: ContinuousClock.Instant?
  private var continuation: CheckedContinuation<(Int, Data), any Error>?
  private var completion: Result<(Int, Data), any Error>?

  init(
    limit: Int, progress: (@Sendable (Int) -> Void)? = nil, source: GmailSource? = nil
  ) {
    self.limit = limit
    self.progress = progress
    self.source = source
  }

  // Where this answer's bytes go instead of `data`, once its status is known.
  private var sink: GmailSource? { status == 200 ? source : nil }
  private var bound: Int { sink == nil ? limit : GmailSource.responseLimit }

  // Sends `request` on `session`. Data arrives in URLSession's chunks, bounded as each one arrives,
  // so a large response never costs one async iteration per byte while the operation gate is held.
  @MainActor static func data(
    for request: URLRequest, session: URLSession, limit: Int,
    progress: (@Sendable (Int) -> Void)? = nil, source: GmailSource? = nil,
    permitted: (@MainActor @Sendable () -> Bool)? = nil
  ) async throws -> (Int, Data) {
    let receiver = BoundedResponse(limit: limit, progress: progress, source: source)
    let task = session.dataTask(with: request)
    task.delegate = receiver
    do {
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          // No suspension between checking permission and starting this task.
          if permitted?() == false {
            task.cancel()
            continuation.resume(throwing: SubmissionDenied())
            return
          }
          receiver.start(continuation)
          task.resume()
        }
      } onCancel: {
        task.cancel()
      }
    } catch {
      if let status = receiver.lock.withLock({ receiver.status }) { GmailTransport.cutOff?(status) }
      throw error
    }
  }

  // Redirects must not carry a bearer token or a credential-carrying body to another host.
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? { nil }

  func start(_ continuation: CheckedContinuation<(Int, Data), any Error>) {
    let completion: Result<(Int, Data), any Error>? = lock.withLock {
      if let completion { return completion }
      self.continuation = continuation
      return nil
    }
    // Cancelling a suspended task can complete before its continuation is installed.
    if let completion { continuation.resume(with: completion) }
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse
  ) async -> URLSession.ResponseDisposition {
    lock.withLock {
      status = (response as? HTTPURLResponse)?.statusCode
      guard status != nil, response.expectedContentLength <= bound else {
        overflow = true
        return .cancel
      }
      if sink == nil, response.expectedContentLength > 0,
        let length = Int(exactly: response.expectedContentLength)
      {
        data.reserveCapacity(length)
      }
      return .allow
    }
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
    let (refused, arrived): (Bool, Int?) = lock.withLock {
      guard !overflow, chunk.count <= bound - received, sink?.receive(chunk) != false else {
        overflow = true
        return (true, nil)
      }
      received += chunk.count
      if sink == nil { data.append(chunk) }
      let now = ContinuousClock.now
      guard progress != nil, status == 200,
        reported.map({ now - $0 >= .milliseconds(100) }) ?? true
      else {
        return (false, nil)
      }
      reported = now
      return (false, received)
    }
    if refused { dataTask.cancel() }
    if let arrived { progress?(arrived) }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
  ) {
    let (continuation, result):
      (CheckedContinuation<(Int, Data), any Error>?, Result<(Int, Data), any Error>) =
        lock.withLock {
          if let completion { return (nil, completion) }
          let continuation = self.continuation
          self.continuation = nil
          let result: Result<(Int, Data), any Error>
          if overflow {
            result = .failure(RegistrationError.unavailable)
          } else if let error {
            result = .failure(error)
          } else if let status {
            result = .success((status, data))
          } else {
            result = .failure(RegistrationError.unavailable)
          }
          completion = result
          return (continuation, result)
        }
    continuation?.resume(with: result)
  }
}
