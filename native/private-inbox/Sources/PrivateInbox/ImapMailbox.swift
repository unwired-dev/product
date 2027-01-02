import Foundation

#if canImport(SwiftMail)
  import Logging
  import SwiftMail
#endif

// A Standards-Based Mailbox Connection's IMAP endpoint. Secure Mail Transport: implicit TLS from the
// first byte, certificates verified against the system's trusted roots, no override.
struct ImapAccount: Codable, Equatable, Sendable {
  let host: String
  let port: Int
  let username: String

  // Hosts, ports and user names an endpoint review can show back unchanged.
  init(host: String, port: Int, username: String) throws {
    let host = host.lowercased()
    guard
      host.range(
        of: "^[a-z0-9]([a-z0-9-]{0,62}[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]{0,62}[a-z0-9])?)+$",
        options: .regularExpression) != nil,
      host.count <= 253, (1...65_535).contains(port), !username.isEmpty, username.count <= 320,
      username.rangeOfCharacter(from: .controlCharacters) == nil
    else { throw RegistrationError.unavailable }
    self.host = host
    self.port = port
    self.username = username
  }

  // The provider subject identifying the connection; its receipt's `imap` provider keeps its
  // identifier and synchronized descriptor apart from every other provider's account.
  var subject: String { "\(host):\(port):\(username)" }
}

// Why an IMAP operation ended; every other failure is unavailable.
public enum ImapFailure: Error, Equatable {
  // The server refused the user name and password.
  case authentication
  // The server could not be reached; a later attempt may succeed.
  case offline
  // TLS could not be established with a verified certificate.
  case insecure
  // The folder's UIDVALIDITY changed or is absent, so this request has no established identity.
  case changed
  case missing
  case tooLarge
  // The server lacks the extension a request needs, such as MOVE or UIDPLUS.
  case unsupported
  // The server returned inconsistent message data or refused a change to an identified message.
  case rejected
  // The connection failed after a change was sent, so the server may have applied it.
  case interrupted
}

// Where COPYUID says a moved or copied message went: its destination UIDVALIDITY and UID.
struct ImapCopy: Sendable, Equatable {
  let uidValidity: UInt32
  let uid: UInt32
}

// A folder's search matches under its UIDVALIDITY: the newest UIDs asked for, newest first, and how
// many matched in all.
struct ImapMatches: Sendable, Equatable {
  let uidValidity: UInt32
  let uids: [UInt32]
  let total: Int
}

struct ImapEnvelope: Sendable, Equatable {
  let uid: UInt32
  let flags: [String]
  // Milliseconds since 1970: the server's internal date, else the Date header.
  let received: Double
  // Milliseconds since 1970: the envelope's date, where it names one.
  var sent: Double?
  let size: Int
  let sender: String
  let address: String
  let subject: String
  // The addresses in its To, Cc and Bcc, with each group's members.
  let recipients: [String]
  // Keep References in order so mail-core can skip malformed IDs when choosing the Thread.
  var messageId: String?
  var inReplyTo: String?
  var references: [String] = []
  // Its top-level Content-Type fields, from which mail-core reads whether it has an attachment.
  var contentTypes: [String] = []
  // Its List-Id fields, from which mail-core reads its mailing list; nil where the read left its
  // fields out.
  var listIds: [String]?
  // Whether its From names more than `address`.
  var severalSenders = false
}

// A message's Content-Type and Content-Disposition fields, unfolded, read without its body.
struct ImapHeaders: Sendable, Equatable {
  let uid: UInt32
  let fields: [ImapHeaderField]
}

struct ImapHeaderField: Sendable, Equatable {
  let name: String
  let value: String
}

// What EXAMINE reported for a folder: its identity, its next UID and how many messages it holds.
struct ImapSelection: Sendable, Equatable {
  let uidValidity: UInt32
  let uidNext: UInt32
  let messages: Int
}

// The messages of the examined folder an envelope read names.
enum ImapEnvelopeRead: Sendable, Equatable {
  case uids([UInt32])
  // `UID n:*`, which always names the newest message, even one below n.
  case from(UInt32)
  // The newest `count` of the folder's `total` messages, by sequence number.
  case newest(count: Int, total: Int)
}

// One Historical Metadata Backfill read: up to `limit` of the newest messages with UIDs from
// `above` up to, not including, `below` (UIDNEXT when nil), and the `known` UIDs to check.
struct ImapHistoryRequest: Sendable, Equatable {
  let folder: String
  let above: UInt32
  let below: UInt32?
  let limit: Int
  let known: [UInt32]
}

// What a history read found: the folder's identity and message count, the messages, the exclusive
// UID the next read starts below, and which known UIDs remain.
struct ImapHistoryPage: Sendable, Equatable {
  let uidValidity: UInt32
  let uidNext: UInt32
  let total: Int
  let messages: [ImapEnvelope]
  let below: UInt32
  let present: [UInt32]
}

protocol ImapProvider: Sendable {
  func verify(_ account: ImapAccount, password: String) async throws
  // Logs in and keeps the session open until it is closed.
  func open(_ account: ImapAccount, password: String) async throws -> any ImapSession
  // One page of the folder's history, newest first, found by bounded UID-range searches.
  func history(_ account: ImapAccount, password: String, request: ImapHistoryRequest) async throws
    -> ImapHistoryPage
  // The raw RFC 5322 message, read without setting \Seen.
  func message(
    _ account: ImapAccount, password: String, folder: String, uidValidity: UInt32, uid: UInt32,
    limit: Int
  ) async throws -> Data
  // The MIME header fields of each message still in the folder, read without any body.
  func headers(
    _ account: ImapAccount, password: String, folder: String, uidValidity: UInt32, uids: [UInt32]
  ) async throws -> [ImapHeaders]
}

#if canImport(SwiftMail)
  // SwiftMail over swift-nio-imap. Each operation opens one authenticated session and closes it, so
  // no connection outlives the work that needed it.
  // shortcut: one login per operation; keep a session per connection when frequent reads need it.
  struct SwiftMailImap: ImapProvider {
    // SwiftMail logs hosts, folder names and server replies; none of them leaves this process.
    static let quiet: Void = LoggingSystem.bootstrap { _ in SwiftLogNoOpLogHandler() }
    // Raises SwiftMail's shorter waits for a greeting or reply, which start at 5 seconds. Only the
    // hosted tests set it.
    var minimumWaitSeconds = 0

    // Connects and logs in; a failure closes the connection.
    private func connected(
      _ account: ImapAccount, _ password: String,
      literalLimit: Int = RegistrationStore.imapMessageLimit
    ) async throws -> IMAPServer {
      _ = Self.quiet
      let server = IMAPServer(
        host: account.host, port: account.port, transportSecurity: .implicitTLS,
        certificateVerificationPolicy: .fullVerification, minimumTLSVersion: .tlsv12,
        // Bound the wire declaration before SwiftMail buffers bytes, even when RFC822.SIZE lies, and
        // stop reading a folder list past 1,000 folders.
        parserLimits: IMAPParserLimits(
          bodySizeLimit: UInt64(literalLimit), messageAttributeLimit: 64,
          maximumListResponses: 1_000),
        minimumCommandTimeoutSeconds: minimumWaitSeconds)
      do {
        try await server.connect()
        do {
          try await server.login(username: account.username, password: password)
        } catch let error as IMAPError {
          switch error {
          case .loginFailed, .authFailed: throw ImapFailure.authentication
          default: throw error
          }
        }
        return server
      } catch {
        try? await server.disconnect()
        throw Self.failure(error)
      }
    }

    private func session<Value: Sendable>(
      _ account: ImapAccount, _ password: String,
      literalLimit: Int = RegistrationStore.imapMessageLimit,
      _ work: @Sendable (IMAPServer) async throws -> Value
    ) async throws -> Value {
      let server = try await connected(account, password, literalLimit: literalLimit)
      do {
        let value = try await work(server)
        try? await server.logout()
        try? await server.disconnect()
        return value
      } catch {
        try? await server.disconnect()
        throw Self.failure(error)
      }
    }

    func open(_ account: ImapAccount, password: String) async throws -> any ImapSession {
      SwiftMailImapSession(server: try await connected(account, password))
    }

    // Classifies by type name: SwiftMail rethrows NIO's own errors, whose modules this target does
    // not import.
    static func failure(_ error: any Error) -> any Error {
      if error is ImapFailure || error is CancellationError { return error }
      if error is FetchReceiveLimitExceededError || error is ExceededResponseBodySizeError {
        return ImapFailure.tooLarge
      }
      let type = String(reflecting: Swift.type(of: error))
      if type.contains("NIOSSL") || type.contains("BoringSSL") { return ImapFailure.insecure }
      if let error = error as? IMAPError {
        switch error {
        case .timeout, .connectionFailed, .greetingFailed: return ImapFailure.offline
        default: return error
        }
      }
      if type.hasPrefix("NIOCore.") || type.hasPrefix("NIOPosix.") || error is POSIXError
        || (error as NSError).domain == NSPOSIXErrorDomain
      {
        return ImapFailure.offline
      }
      return error
    }

    // A metadata FETCH receives at most one reply per message it names, 100 unsolicited ones, and
    // `bytes` of streamed sections such as BODY[HEADER.FIELDS]; SwiftMail refuses more before
    // keeping it and closes the connection.
    static func limits(_ messages: Int, bytes: UInt64 = 0) -> FetchReceiveLimits {
      FetchReceiveLimits(maximumReplies: messages + 100, maximumPayloadBytes: bytes)
    }

    // The replies to a FETCH, one per message by ascending UID: only those for `uids` when it named
    // them. A server may add the flags of any message another client changes (#4691). A message with
    // two replies keeps the one that holds more of its envelope, with the latest flags that name
    // it. A UID FETCH can renumber messages, so a reply without a UID may be for any of them.
    //
    // `fields`: the read asked for header fields. SwiftMail gives them to the first reply with their
    // sequence number. When replies with one number name two messages, their owner is unknown and the
    // read is refused.
    static func replies(
      _ infos: [MessageInfo], to uids: [UInt32]? = nil, fields: Bool = false
    ) throws -> [MessageInfo] {
      let named = uids.map(Set.init)
      let numbered = Dictionary(grouping: infos, by: \.sequenceNumber.value)
      if fields, numbered.values.contains(where: { Set($0.compactMap(\.uid?.value)).count > 1 }) {
        throw ImapFailure.tooLarge
      }
      var found: [UInt32: MessageInfo] = [:]
      for var info in infos {
        guard let uid = info.uid?.value, named?.contains(uid) != false else { continue }
        if fields, let first = numbered[info.sequenceNumber.value]?.first {
          info.references = first.references
          info.additionalHeaderFields = first.additionalHeaderFields
        }
        guard let other = found[uid] else {
          found[uid] = info
          continue
        }
        var (full, partial) = detail(info) > detail(other) ? (info, other) : (other, info)
        full.flags = info.flags
        full.references = full.references ?? partial.references
        full.additionalHeaderFields = full.additionalHeaderFields ?? partial.additionalHeaderFields
        found[uid] = full
      }
      return found.sorted { $0.key < $1.key }.map(\.value)
    }

    // How much a reply holds of what an envelope read asks for. An unsolicited one holds flags and at
    // most a size.
    private static func detail(_ info: MessageInfo) -> Int {
      [
        info.size != nil, info.internalDate != nil, info.date != nil, info.messageId != nil,
        info.subject != nil, !info.fromAddresses.isEmpty,
      ].count { $0 }
    }

    // Reads the envelopes `fetch` names, which are those of `uids` when it names UIDs, with each
    // message's References, Content-Type and List-Id fields, whose literals the read may send within
    // the MIME header budget for each message it names. Past it, or past the session's literal limit,
    // SwiftMail drops the read and its connection and logs in again for the next command: the
    // examined folder is examined again and its envelopes read without those fields, so one message's
    // field cannot stall its folder. So are they when a field's owner is unknown.
    static func envelopes(
      _ server: IMAPServer, examined: (folder: String, uidValidity: UInt32)?,
      uids: [UInt32]? = nil,
      _ fetch: (_ headerFields: [String]?, _ limits: (Int) -> FetchReceiveLimits) async throws
        -> [MessageInfo]
    ) async throws -> [ImapEnvelope] {
      let infos: [MessageInfo]
      do {
        infos = try replies(
          try await fetch(["References", "Content-Type", "List-Id"]) {
            limits($0, bytes: UInt64($0 * RegistrationStore.imapHeaderLimit))
          }, to: uids, fields: true)
      } catch
        where failure(error) as? ImapFailure == .tooLarge
        || String(reflecting: Swift.type(of: error)).hasSuffix("IMAPDecoderError")
      {
        guard let examined else { throw error }
        guard
          try await examine(server, folder: examined.folder).uidValidity.value
            == examined.uidValidity
        else { throw ImapFailure.changed }
        return try replies(try await fetch(nil) { limits($0) }, to: uids).filter { detail($0) > 1 }
          .compactMap { envelope($0, fields: false) }
      }
      return infos.filter { detail($0) > 1 }.compactMap { envelope($0, fields: true) }
    }

    func verify(_ account: ImapAccount, password: String) async throws {
      try await session(account, password) { server in
        _ = try await Self.examine(server, folder: "INBOX")
      }
    }

    static func examine(_ server: IMAPServer, folder: String) async throws -> Mailbox.Selection {
      let selection = try await server.examineMailbox(folder)
      // SwiftMail defaults to zero when EXAMINE omits UIDVALIDITY. No UID is safe to reuse then.
      guard selection.uidValidity.value > 0 else { throw ImapFailure.changed }
      return selection
    }

    // Searches at most eight UID ranges below the cursor, each up to four times wider than the last,
    // so every request stays bounded however sparse the folder's UIDs are; no extension is needed.
    func history(_ account: ImapAccount, password: String, request: ImapHistoryRequest) async throws
      -> ImapHistoryPage
    {
      try await session(account, password) { server in
        // A folder deleted since it was listed is skipped, not a failure of the whole backfill.
        let selection: Mailbox.Selection
        do {
          selection = try await Self.examine(server, folder: request.folder)
        } catch IMAPError.selectFailed {
          throw ImapFailure.missing
        }
        var next = selection.uidNext.value
        if next == 0, let latest = selection.latest(1) {
          let newest = try await server.fetchMessageInfosBulk(
            using: latest, options: .uidFlagsOnly, limits: Self.limits(1))
          next = (newest.compactMap { $0.uid?.value }.max() ?? 0) &+ 1
        }
        let known = UIDSet(request.known.map(UID.init))
        let present =
          request.known.isEmpty
          ? []
          : try Self.replies(
            try await server.fetchMessageInfosBulk(
              using: known, options: .uidFlagsOnly, limits: Self.limits(known.count)),
            to: request.known
          ).compactMap { $0.uid?.value }
        let floor = max(request.above, 1)
        var high = request.below ?? next
        var span = UInt32(request.limit)
        var found: [UInt32] = []
        var searches = 0
        while found.count < request.limit, high > floor, searches < 8 {
          searches += 1
          let low = high - min(span, high - floor)
          let result: ExtendedSearchResult<UID> = try await server.extendedSearch(
            identifierSet: UIDSet(UID(low)...UID(high - 1)), criteria: [.all])
          // Clamp each reported range to the searched window before expanding it: an untrusted server
          // may answer with billions of identifiers.
          for range in (result.all ?? UIDSet()).ranges.reversed() where found.count <= request.limit
          {
            let lower = max(range.lowerBound, Int(low))
            let upper = min(range.upperBound, Int(high) - 1)
            if lower <= upper {
              found += (lower...upper).reversed().prefix(request.limit + 1 - found.count)
                .map { UInt32($0) }
            }
          }
          high = low
          span = min(span &* 4, 1 << 16)
        }
        let kept = Array(found.prefix(request.limit))
        let messages =
          kept.isEmpty
          ? []
          : try await Self.envelopes(
            server, examined: (request.folder, selection.uidValidity.value), uids: kept
          ) { fields, limits in
            try await server.fetchMessageInfosBulk(
              using: UIDSet(kept.map(UID.init)), options: .slim, headerFields: fields,
              limits: limits(kept.count))
          }
        return ImapHistoryPage(
          uidValidity: selection.uidValidity.value,
          uidNext: max(next, (found.max() ?? 0) &+ 1), total: selection.messageCount,
          messages: messages, below: found.count > request.limit ? (kept.last ?? high) : high,
          present: present)
      }
    }

    func message(
      _ account: ImapAccount, password: String, folder: String, uidValidity: UInt32, uid: UInt32,
      limit: Int
    ) async throws -> Data {
      // UInt32.max is SwiftMail's wildcard. It must never select a different message.
      guard uid > 0, uid != UID.latest.value, limit > 0, limit <= RegistrationStore.imapMessageLimit
      else { throw ImapFailure.missing }
      // SwiftMail bounds each FETCH group separately. A second matching group can be
      // buffered until the tagged reply. Limit both buffers to a single range each.
      let window = min(limit, 1024 * 1024)
      return try await session(account, password, literalLimit: window) { server in
        // Every range must belong to the same selection and UIDVALIDITY check.
        await server.setReconnectsInsideCommands(false)
        let selection = try await server.examineMailbox(folder)
        // EXAMINE can omit UIDVALIDITY. That does not prove that the message is gone.
        guard selection.uidValidity.value > 0 else { throw ImapFailure.rejected }
        guard selection.uidValidity.value == uidValidity else { throw ImapFailure.changed }
        guard
          let info = try Self.replies(
            try await server.fetchMessageInfosBulk(
              using: UIDSet(UID(uid)), options: [.size], limits: Self.limits(1)), to: [uid]
          ).first
        else { throw ImapFailure.missing }
        guard let size = info.size, (0...limit).contains(size) else { throw ImapFailure.tooLarge }
        // SwiftMail 1.18 validates the UID, origin, section and a single literal only on
        // ranged reads. Its Section([]) initializer substitutes part 1. Decode the pinned
        // Section representation and fail closed if it no longer describes the whole message.
        let whole = try JSONDecoder().decode(
          SwiftMail.Section.self, from: Data(#"{"numbers":[]}"#.utf8))
        guard whole.components.isEmpty else { throw ImapFailure.unsupported }
        do {
          var raw = Data()
          while true {
            try Task.checkCancellation()
            // A server may report a few bytes too few (#4902), so only a short range ends the
            // source. Ask for one byte past the limit, so a source that reaches it ends too.
            let count = min(window, limit - raw.count + 1)
            let part = try await server.fetchPart(
              section: whole, of: UID(uid), offset: raw.count, count: count)
            guard part.count <= limit - raw.count else { throw ImapFailure.tooLarge }
            raw.append(part)
            if part.count < count {
              guard raw.count >= size else { throw ImapFailure.rejected }
              return raw
            }
          }
        } catch PartialFetchError.messageNotFound {
          throw ImapFailure.missing
        } catch PartialFetchError.invalidResponse {
          throw ImapFailure.rejected
        }
      }
    }

    func headers(
      _ account: ImapAccount, password: String, folder: String, uidValidity: UInt32, uids: [UInt32]
    ) async throws -> [ImapHeaders] {
      // Each header literal has the MIME header budget, and so does each message in the read's total;
      // larger declarations refuse the read.
      try await session(account, password, literalLimit: RegistrationStore.imapHeaderLimit) {
        server in
        let selection = try await Self.examine(server, folder: folder)
        guard selection.uidValidity.value == uidValidity else { throw ImapFailure.changed }
        // Request only BODY.PEEK[HEADER.FIELDS (...)], without any body part.
        let infos: [MessageInfo]
        do {
          let named = UIDSet(uids.map(UID.init))
          infos = try await server.fetchMessageInfosBulk(
            using: named, options: [], headerFields: ["Content-Type", "Content-Disposition"],
            limits: Self.limits(
              named.count, bytes: UInt64(named.count * RegistrationStore.imapHeaderLimit)))
        } catch  where String(reflecting: Swift.type(of: error)).hasSuffix("IMAPDecoderError") {
          throw ImapFailure.tooLarge
        }
        return try Self.replies(infos, to: uids, fields: true).compactMap { info in
          info.uid.map { uid in
            ImapHeaders(
              uid: uid.value,
              fields: (info.additionalHeaderFields ?? []).map {
                ImapHeaderField(name: $0.name, value: $0.value)
              })
          }
        }
      }
    }

    static func flag(_ flag: Flag) -> String {
      switch flag {
      case .seen: "\\Seen"
      case .answered: "\\Answered"
      case .flagged: "\\Flagged"
      case .deleted: "\\Deleted"
      case .draft: "\\Draft"
      case .custom(let name): name
      }
    }

    // `fields`: the read asked for its References, Content-Type and List-Id fields.
    static func envelope(_ info: MessageInfo, fields: Bool) -> ImapEnvelope? {
      guard let uid = info.uid?.value else { return nil }
      let from = info.fromAddresses.lazy.compactMap { entry -> EmailAddress? in
        if case .mailbox(let address) = entry { return address }
        return nil
      }.first
      let date = info.internalDate ?? info.date ?? Date(timeIntervalSince1970: 0)
      let named = { (name: String) in
        (info.additionalHeaderFields ?? []).filter {
          $0.name.caseInsensitiveCompare(name) == .orderedSame
        }.map(\.value)
      }
      return ImapEnvelope(
        uid: uid, flags: info.flags.map(flag),
        received: (date.timeIntervalSince1970 * 1000).rounded(),
        sent: info.date.map { ($0.timeIntervalSince1970 * 1000).rounded() },
        size: info.size ?? 0, sender: from?.name ?? from?.address ?? info.from ?? "",
        address: from?.address ?? "", subject: info.subject ?? "",
        recipients: (info.toAddresses + info.ccAddresses + info.bccAddresses).mailboxes.map(
          \.address),
        messageId: info.messageId?.description, inReplyTo: info.inReplyTo?.description,
        references: info.references?.map(\.description) ?? [],
        contentTypes: named("Content-Type"), listIds: fields ? named("List-Id") : nil,
        severalSenders: info.fromAddresses.count > 1)
    }
  }

#else
  // The synthetic metadata check compiles these sources without Swift packages; every host and
  // the storage probe link SwiftMail.
  struct SwiftMailImap: ImapProvider {
    func verify(_ account: ImapAccount, password: String) async throws {
      throw ImapFailure.offline
    }
    func open(_ account: ImapAccount, password: String) async throws -> any ImapSession {
      throw ImapFailure.offline
    }
    func history(_ account: ImapAccount, password: String, request: ImapHistoryRequest)
      async throws -> ImapHistoryPage
    {
      throw ImapFailure.offline
    }
    func message(
      _ account: ImapAccount, password: String, folder: String, uidValidity: UInt32, uid: UInt32,
      limit: Int
    ) async throws -> Data {
      throw ImapFailure.offline
    }
    func headers(
      _ account: ImapAccount, password: String, folder: String, uidValidity: UInt32,
      uids: [UInt32]
    ) async throws -> [ImapHeaders] {
      throw ImapFailure.offline
    }
  }
#endif

extension RegistrationStore {
  // Bounds a message read: the same per-message limit as Gmail's received mail.
  nonisolated static let imapMessageLimit = 40 * 1024 * 1024
  // Prefetch requests at most 20 UIDs, with the MIME header budget per message.
  nonisolated static let imapHeaderLimit = 256 * 1024
  nonisolated static let imapHeaderMessages = 20

  // The connection's IMAP account and password, while it is connected and still this account.
  func imapConnection(_ id: String) throws -> (ImapAccount, String, MailboxConnection) {
    guard let saved = try load(), saved.accountRemoval == nil,
      let connection = saved.connection(id),
      connection.authorizationNeeded != true, let account = connection.imap
    else { throw refused(id) }
    return (account, String(decoding: connection.credential, as: UTF8.self), connection)
  }

  // Verifies the IMAP login, then the SMTP login on its own, and only then adds the connection, or
  // repairs the connection for the same account and address. `smtpPassword` is a separate SMTP
  // password; without one SMTP uses the IMAP password. Passwords stay in this device's record.
  func connectImap(
    address: String, account: ImapAccount, password: String, smtp: SmtpAccount,
    smtpPassword: String?
  ) async throws -> [String: Any] {
    guard let product = try saved().product, product.pending != true,
      Self.envelopeAddress(address), !password.isEmpty, smtpPassword?.isEmpty != true
    else { throw RegistrationError.unavailable }
    try await answer { try await self.imap.verify(account, password: password) }
    try Task.checkCancellation()
    try await answer { [password = smtpPassword ?? password] in
      try await self.smtp.verify(smtp, password: password)
    }
    try Task.checkCancellation()
    let current = try saved()
    guard current.accountRemoval == nil,
      current.product?.productAccountId == product.productAccountId,
      current.product?.trustedDeviceId == product.trustedDeviceId
    else { throw RegistrationError.unavailable }
    let receipt = GmailRegistrationReceipt(
      subject: account.subject, address: address, provider: .imap)
    try addConnection(
      credential: Data(password.utf8), receipt: receipt, imap: account, smtp: smtp,
      smtpCredential: smtpPassword.map { Data($0.utf8) })
    return ["connection": MailboxConnection.id(receipt), "address": address]
  }

  // Checks a saved IMAP connection's login, which every launch repeats before its mail opens.
  func verifyImap(_ id: String) async throws {
    guard let connection = try saved().connection(id), let account = connection.imap else {
      throw RegistrationError.unavailable
    }
    // `asking` here too, because a refusal that arrives after the time limit still counts.
    try await answer { [credential = connection.credential] in
      try await self.asking(id) {
        try await self.imap.verify(
          account, password: String(decoding: credential, as: UTF8.self))
      }
    }
    var saved = try saved()
    // A connection removed or re-added meanwhile is not verified by this login.
    guard saved.connection(id)?.credential == connection.credential else {
      throw RegistrationError.unavailable
    }
    saved.update(id) { $0.authorizationNeeded = nil }
    try save(saved)
    verifiedMailboxes.insert(id)
    cacheOnlyMailboxes.remove(id)
  }

  // Runs one IMAP operation for a verified connection at the generation the caller opened. Work
  // that finishes after a removal, sign-out or another verification is discarded.
  func imapWork<Value>(
    connection id: String, address: String, generation expected: String,
    _ work: (ImapAccount, String) async throws -> Value
  ) async throws -> Value {
    let generation = mailboxGeneration(id)
    guard generation.uuidString == expected else { throw PrivateInboxError.mailboxInvalidated }
    _ = try mailboxAccount(id)
    guard verifiedMailboxes.contains(id) else { throw RegistrationError.unavailable }
    // The server can outlast the connection, so its separate SMTP password is not kept meanwhile.
    let (account, password, receipt) = try {
      let (account, password, connection) = try imapConnection(id)
      return (account, password, connection.receipt)
    }()
    guard receipt.address == address else { throw PrivateInboxError.mailboxInvalidated }
    let value: Value
    do {
      value = try await work(account, password)
    } catch ImapFailure.authentication {
      throw refused(id)
    }
    guard generation == mailboxGeneration(id), verifiedMailboxes.contains(id),
      (try? imapConnection(id))?.2.receipt.subject == receipt.subject
    else { throw PrivateInboxError.mailboxInvalidated }
    return value
  }

  // One history page of at most 500 messages, checking at most 500 known UIDs.
  func imapHistory(
    connection: String, address: String, generation: String, request: ImapHistoryRequest
  ) async throws -> [String: Any] {
    guard Self.imapFolderName(request.folder), request.above > 0,
      request.below.map({ $0 > 0 }) ?? true, (1...500).contains(request.limit),
      request.known.count <= 500
    else { throw RegistrationError.unavailable }
    let page = try await imapWork(connection: connection, address: address, generation: generation)
    {
      try await imap.history($0, password: $1, request: request)
    }
    return [
      "uidValidity": Double(page.uidValidity), "uidNext": Double(page.uidNext),
      "total": Double(page.total), "messages": page.messages.map(Self.envelopeReply),
      "below": Double(page.below), "present": page.present.map(Double.init),
    ]
  }

  nonisolated static func imapFolderName(_ name: String) -> Bool {
    // Control characters (category Cc) only: format characters such as an emoji's joiners stay.
    !name.isEmpty && name.count <= 1_000
      && !name.unicodeScalars.contains { $0.properties.generalCategory == .control }
  }

  nonisolated static func envelopeReply(_ envelope: ImapEnvelope) -> [String: Any] {
    var reply: [String: Any] = [
      "uid": Double(envelope.uid), "flags": envelope.flags, "received": envelope.received,
      "size": Double(envelope.size), "sender": envelope.sender, "address": envelope.address,
      "subject": envelope.subject, "recipients": envelope.recipients,
    ]
    if let sent = envelope.sent { reply["sent"] = sent }
    if let messageId = envelope.messageId { reply["messageId"] = messageId }
    if let inReplyTo = envelope.inReplyTo { reply["inReplyTo"] = inReplyTo }
    if !envelope.references.isEmpty { reply["references"] = envelope.references }
    if !envelope.contentTypes.isEmpty { reply["contentTypes"] = envelope.contentTypes }
    if let listIds = envelope.listIds { reply["listIds"] = listIds }
    if envelope.severalSenders { reply["severalSenders"] = true }
    return reply
  }

  // The raw message as standard base64.
  func imapMessage(
    connection: String, address: String, generation: String, folder: String, uidValidity: UInt32,
    uid: UInt32
  ) async throws -> [String: Any] {
    let raw = try await originalMessage(
      connection: connection, address: address, generation: generation, folder: folder,
      uidValidity: uidValidity, uid: uid)
    return ["data": raw.base64EncodedString()]
  }

  func originalMessage(
    connection: String, address: String, generation: String, folder: String, uidValidity: UInt32,
    uid: UInt32
  ) async throws -> Data {
    guard Self.imapFolderName(folder), uidValidity > 0, uid > 0 else {
      throw RegistrationError.unavailable
    }
    let raw = try await imapWork(connection: connection, address: address, generation: generation) {
      try await imap.message(
        $0, password: $1, folder: folder, uidValidity: uidValidity, uid: uid,
        limit: Self.imapMessageLimit)
    }
    guard raw.count <= Self.imapMessageLimit else { throw ImapFailure.tooLarge }
    return raw
  }

  // The Content-Type and Content-Disposition fields of up to 20 messages, without their bodies.
  func imapHeaders(
    connection: String, address: String, generation: String, folder: String, uidValidity: UInt32,
    uids: [UInt32]
  ) async throws -> [String: Any] {
    guard Self.imapFolderName(folder), uidValidity > 0,
      (1...Self.imapHeaderMessages).contains(uids.count),
      uids.allSatisfy({ $0 > 0 })
    else { throw RegistrationError.unavailable }
    let found = try await imapWork(connection: connection, address: address, generation: generation)
    {
      try await imap.headers(
        $0, password: $1, folder: folder, uidValidity: uidValidity, uids: uids)
    }
    return [
      "messages": found.map { message in
        [
          "uid": Double(message.uid),
          "headers": message.fields.map { ["name": $0.name, "value": $0.value] },
        ] as [String: Any]
      }
    ]
  }
}
