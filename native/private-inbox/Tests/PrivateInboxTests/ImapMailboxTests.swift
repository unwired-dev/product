import Foundation
import Network
import Testing

@testable import PrivateInbox

// Names this launch of the test process to the hosted IMAP fixture, whose state is per launch.
let hostedImapPassword = "synthetic-password-\(UUID().uuidString)"
// The unchanged engine, except that it waits out a hosted Mac that pauses for longer than
// SwiftMail's five-second waits, which would read as `.offline` (#2341, #4529).
let hostedImap = SwiftMailImap(minimumWaitSeconds: 60)

// A controlled IMAP server: logins and folder reads answer as configured, and every request names
// the account and password it presented.
final class ControlledImap: ImapProvider, @unchecked Sendable {
  private let lock = NSLock()
  private var calls: [(String, String)] = []
  var failure: ImapFailure?
  var refusedUsername: String?
  static let messages = [
    ImapEnvelope(
      uid: 11, flags: ["\\Seen"], received: 1_760_000_000_000,
      sent: 1_759_900_000_000, size: 120,
      sender: "Synthetic Sender", address: "sender@example.invalid", subject: "Synthetic",
      recipients: ["alex@example.invalid"], messageId: "<reply@example.invalid>",
      references: ["<root@example.invalid>"], contentTypes: ["multipart/mixed; boundary=b"],
      listIds: [])
  ]

  // The Inbox. A test replaces it to serve a longer history or to expunge messages.
  var inbox = ControlledImap.messages

  func requests() -> [(String, String)] {
    lock.withLock { calls }
  }
  private func record(_ operation: String, _ password: String) throws {
    try lock.withLock {
      calls.append((operation, password))
      if let failure { throw failure }
    }
  }
  var duringVerify: (@MainActor @Sendable () async -> Void)?
  func verify(_ account: ImapAccount, password: String) async throws {
    try record("verify", password)
    await duringVerify?()
    if account.username == refusedUsername { throw ImapFailure.authentication }
  }
  // Sessions opened, in order; with `holdFolders`, a session's folder listing waits for its close.
  var holdFolders = false
  var sentFolder = false
  var didMove: (@MainActor @Sendable () throws -> Void)?
  var duringAppend: (@MainActor @Sendable () async -> Void)?
  private var opened: [ControlledImapSession] = []
  func sessions() -> [ControlledImapSession] { lock.withLock { opened } }
  func open(_ account: ImapAccount, password: String) async throws -> any ImapSession {
    try record("open", password)
    let session = ControlledImapSession(
      hold: holdFolders, sentFolder: sentFolder, inbox: inbox, didMove: didMove)
    session.duringAppend = duringAppend
    lock.withLock { opened.append(session) }
    return session
  }
  func message(
    _ account: ImapAccount, password: String, folder: String, uidValidity: UInt32, uid: UInt32,
    limit: Int
  ) async throws -> Data {
    try record("message \(folder) \(uidValidity) \(uid)", password)
    return Data("Subject: Synthetic\r\n\r\nBody".utf8)
  }
  func history(_ account: ImapAccount, password: String, request: ImapHistoryRequest) async throws
    -> ImapHistoryPage
  {
    try record("history \(request.folder) \(request.below ?? 0)", password)
    let range = inbox.filter { $0.uid >= request.above && $0.uid < request.below ?? .max }
      .sorted { $0.uid > $1.uid }
    let page = Array(range.prefix(request.limit))
    let present = Set(inbox.map(\.uid))
    return ImapHistoryPage(
      uidValidity: 7, uidNext: (inbox.map(\.uid).max() ?? 0) + 1, total: inbox.count,
      messages: page, below: page.count < range.count ? page.last?.uid ?? 1 : request.above,
      present: request.known.filter(present.contains))
  }
  func headers(
    _ account: ImapAccount, password: String, folder: String, uidValidity: UInt32, uids: [UInt32]
  ) async throws -> [ImapHeaders] {
    try record("headers \(folder) \(uidValidity) \(uids)", password)
    return uids.map {
      ImapHeaders(uid: $0, fields: [ImapHeaderField(name: "content-type", value: "text/plain")])
    }
  }
}

// A controlled session: it lists the Inbox, records each change command and its close. With `hold`,
// a listing waits for `release()`, a controlled late completion that shows a closed handle ignores
// the result. IDLE on the Inbox reports new mail; on any other folder it waits until the
// session closes.
final class ControlledImapSession: ImapSession, @unchecked Sendable {
  private let lock = NSLock()
  private let hold: Bool
  private var held: CheckedContinuation<Void, Never>?
  private var idling: CheckedContinuation<Void, Never>?
  private var ended = false
  private var issued: [String] = []
  private let sentFolder: Bool
  private let inbox: [ImapEnvelope]
  private let didMove: (@MainActor @Sendable () throws -> Void)?
  init(
    hold: Bool, sentFolder: Bool = false, inbox: [ImapEnvelope] = ControlledImap.messages,
    didMove: (@MainActor @Sendable () throws -> Void)? = nil
  ) {
    self.hold = hold
    self.sentFolder = sentFolder
    self.inbox = inbox.sorted { $0.uid > $1.uid }
    self.didMove = didMove
  }

  var waiting: Bool { lock.withLock { held != nil || idling != nil } }
  var closed: Bool { lock.withLock { ended } }
  var commands: [String] { lock.withLock { issued } }
  private func command(_ text: String) { lock.withLock { issued.append(text) } }
  func release() {
    lock.withLock {
      held?.resume()
      held = nil
    }
  }
  func capabilities() async throws -> [String] { ["IMAP4rev1", "MOVE"] }
  func examine(_ folder: String) async throws -> ImapSelection {
    ImapSelection(uidValidity: 7, uidNext: (inbox.first?.uid ?? 0) + 1, messages: inbox.count)
  }
  func envelopes(_ read: ImapEnvelopeRead) async throws -> [ImapEnvelope] {
    switch read {
    case .uids(let uids): return inbox.filter { uids.contains($0.uid) }
    case .from(let uid):
      let arrivals = inbox.filter { $0.uid >= uid }
      return arrivals.isEmpty ? Array(inbox.prefix(1)) : arrivals
    case .newest(let count, _): return Array(inbox.prefix(count))
    }
  }
  // Messages appended, in order; a Message-ID search counts the appended copies that carry it.
  private var stored: [Data] = []
  func appended() -> [Data] { lock.withLock { stored } }
  func search(_ folder: String, for criterion: ImapSearchCriterion, newest: Int, below: UInt32?)
    async throws -> ImapMatches
  {
    guard case .messageId(let messageId) = criterion else {
      return ImapMatches(uidValidity: 7, uids: [11], total: 2)
    }
    let copies = lock.withLock { stored.filter { $0.range(of: Data(messageId.utf8)) != nil } }
    return ImapMatches(uidValidity: 7, uids: [], total: copies.count)
  }
  var duringAppend: (@MainActor @Sendable () async -> Void)?
  func append(_ folder: String, message: Data, flags: [ImapStoredFlag], date: Date?) async throws
    -> ImapCopy?
  {
    await duringAppend?()
    lock.withLock { stored.append(message) }
    return nil
  }
  func folders() async throws -> ImapListing {
    if hold {
      await withCheckedContinuation { continuation in lock.withLock { held = continuation } }
    }
    return ImapListing(
      folders: [ImapListedFolder(name: "INBOX", attributes: ["\\HasNoChildren"], delimiter: "/")]
        + (sentFolder
          ? [ImapListedFolder(name: "Filed", attributes: ["\\Sent"], delimiter: "/")] : []))
  }
  func select(_ folder: String) async throws -> UInt32 {
    command("select \(folder)")
    return 7
  }
  func flags(_ uids: [UInt32]) async throws -> [UInt32: [String]] {
    command("flags \(uids)")
    let present = inbox.map(\.uid).filter(uids.contains)
    return Dictionary(uniqueKeysWithValues: present.map { ($0, ["\\Seen"]) })
  }
  func store(_ uid: UInt32, flag: ImapStoredFlag, set: Bool) async throws {
    command("store \(uid) \(flag.rawValue) \(set)")
  }
  func move(_ uid: UInt32, to destination: String) async throws -> ImapCopy? {
    command("move \(uid) \(destination)")
    try await didMove?()
    return ImapCopy(uidValidity: 9, uid: 21)
  }
  func copy(_ uid: UInt32, to destination: String) async throws -> ImapCopy? {
    command("copy \(uid) \(destination)")
    return nil
  }
  func expunge(_ uid: UInt32) async throws { command("expunge \(uid)") }
  func idle(folder: String, seconds: Int) async throws -> [String] {
    guard folder != "INBOX" else { return ["exists"] }
    await withCheckedContinuation { continuation in
      lock.withLock {
        if ended { continuation.resume() } else { idling = continuation }
      }
    }
    throw ImapFailure.offline
  }
  func close() async {
    lock.withLock {
      ended = true
      idling?.resume()
      idling = nil
    }
  }
}

// A controlled SMTP server: logins and submissions answer as configured, and each names the
// endpoint and password it presented.
final class ControlledSmtp: SmtpProvider, @unchecked Sendable {
  struct Submission: Equatable {
    let account: SmtpAccount
    let password: String
    let from: String
    let to: [String]
    let message: Data
  }
  private let lock = NSLock()
  private var verified: [(SmtpAccount, String)] = []
  private var submitted: [Submission] = []
  var failure: (any Error)?
  // Runs before the server has the message.
  var beforeSend: (@MainActor @Sendable () async -> Void)?
  var duringSend: (@MainActor @Sendable () async -> Void)?

  func logins() -> [(SmtpAccount, String)] { lock.withLock { verified } }
  func submissions() -> [Submission] { lock.withLock { submitted } }

  var duringVerify: (@MainActor @Sendable () async -> Void)?
  func verify(_ account: SmtpAccount, password: String) async throws {
    try lock.withLock {
      verified.append((account, password))
      if let failure { throw failure }
    }
    await duringVerify?()
  }
  func send(
    _ account: SmtpAccount, password: String, from: String, to: [String], message: Data
  ) async throws {
    await beforeSend?()
    // The real client checks this once the server is ready for the message.
    guard await GmailTransport.submissionAllowed?() != false else { throw SmtpFailure.offline }
    await duringSend?()
    try lock.withLock {
      if let failure { throw failure }
      submitted.append(
        Submission(account: account, password: password, from: from, to: to, message: message))
    }
  }
}

extension PrivateInboxTests {
  // An IMAP connection keeps its password in the device record only, never reaches Google, and its
  // reads stay with the connection generation that verified it.
  // A signed-in store over a controlled IMAP server; `cleanup` removes its device records.
  @MainActor private func imapStore(
    _ imap: ControlledImap, google: SyntheticGoogleRegistrationProvider
  )
    async throws -> (store: RegistrationStore, cleanup: () -> Void)
  {
    let service = "dev.unwired.registration.tests.\(UUID().uuidString)"
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let keys = DeviceKeychain(service: service)
    let store = RegistrationStore(
      keys: keys, deployment: "https://synthetic.example.invalid", clientID: "synthetic-client",
      provider: google, imap: imap, smtp: ControlledSmtp(),
      mailCache: PrivateInboxStore(directory: directory, service: service),
      connect: { identity, _, _ in
        ProductRegistrationReceipt(
          productAccountId: "account-" + identity.subject, trustedDeviceId: "synthetic-device",
          trustedDeviceCredential: String(repeating: "a", count: 64))
      })
    _ = try await store.signIn()
    return (
      store,
      {
        try? keys.remove("registration")
        try? DeviceKeychain(service: service + ".database").remove("encryption-key")
        try? FileManager.default.removeItem(at: directory)
      }
    )
  }

  @Test @MainActor func imapConnectionKeepsItsPasswordAndGeneration() async throws {
    let google = SyntheticGoogleRegistrationProvider()
    let imap = ControlledImap()
    let smtp = try SmtpAccount(
      host: "smtp.example.invalid", port: 465, startTLS: false, username: "alex")
    let (store, cleanup) = try await imapStore(imap, google: google)
    defer { cleanup() }
    let account = try ImapAccount(host: "IMAP.Example.Invalid", port: 993, username: "alex")
    #expect(account.host == "imap.example.invalid")
    for (host, port, username) in [
      ("example", 993, "alex"), ("imap.example.invalid", 0, "alex"),
      ("imap.example.invalid", 993, ""), ("imap.example.invalid", 993, "alex\r\nA1 LOGOUT"),
      ("-imap.example.invalid", 993, "alex"),
    ] {
      #expect(throws: RegistrationError.unavailable) {
        _ = try ImapAccount(host: host, port: port, username: username)
      }
    }

    // A refused login stores nothing.
    imap.failure = .authentication
    await #expect(throws: ImapFailure.authentication) {
      _ = try await store.connectImap(
        address: "alex@example.invalid", account: account, password: "app-password", smtp: smtp,
        smtpPassword: nil)
    }
    #expect(try store.saved().connections.isEmpty)
    imap.failure = nil
    // An address SMTP could not carry as its envelope sender reaches no server.
    let attempts = imap.requests().count
    for address in [
      "alex@example.invalid, sam@example.invalid", "\"alex\"@example.invalid",
      "<alex@example.invalid>", "alex@example.invalid\n", "alex\u{7}@example.invalid",
      "alex..lee@example.invalid",
    ] {
      await #expect(throws: RegistrationError.unavailable) {
        _ = try await store.connectImap(
          address: address, account: account, password: "app-password", smtp: smtp,
          smtpPassword: nil)
      }
    }
    #expect(imap.requests().count == attempts)
    let reply = try await store.connectImap(
      address: "alex@example.invalid", account: account, password: "app-password", smtp: smtp,
      smtpPassword: nil)
    let id = try #require(reply["connection"] as? String)
    #expect(id == MailboxConnection.id(subject: "imap:imap.example.invalid:993:alex"))
    let projection = try #require(try store.registration())
    let listed = try #require((projection["mailboxes"] as? [[String: Any]])?.first)
    #expect(listed["provider"] as? String == "imap")
    #expect(
      listed["imap"] as? [String: AnyHashable]
        == ["host": "imap.example.invalid", "port": 993, "username": "alex"])
    #expect(listed["access"] as? String == "verified")
    let encoded = try JSONSerialization.data(withJSONObject: projection)
    #expect(encoded.range(of: Data("app-password".utf8)) == nil)

    // Gmail paths never present the IMAP password to Google.
    let generation = store.mailboxGeneration(id).uuidString
    await #expect(throws: RegistrationError.unavailable) {
      _ = try await store.refreshMailbox(id)
    }
    await #expect(throws: RegistrationError.unavailable) {
      _ = try await store.gmail(
        path: "profile", query: [], connection: id, address: "alex@example.invalid",
        generation: generation)
    }
    #expect(google.gmailRequests.isEmpty && google.refreshes == 0)

    let session = try #require(
      try await store.imapOpen(
        connection: id, address: "alex@example.invalid", generation: generation)["session"]
        as? String)
    let folders = try await store.imapListFolders(
      connection: id, address: "alex@example.invalid", generation: generation, session: session)
    let folder = try #require((folders["folders"] as? [[String: Any]])?.first)
    #expect(folder["name"] as? String == "INBOX" && folder["delimiter"] as? String == "/")
    #expect(folder["attributes"] as? [String] == ["\\HasNoChildren"])
    let capabilities = try await store.imapCapabilities(
      connection: id, address: "alex@example.invalid", generation: generation, session: session)
    #expect(capabilities["capabilities"] as? [String] == ["IMAP4rev1", "MOVE"])
    let selection = try await store.imapExamine(
      connection: id, address: "alex@example.invalid", generation: generation, session: session,
      folder: "INBOX")
    #expect(selection["uidValidity"] as? Double == 7 && selection["messages"] as? Double == 1)
    let envelopes = try await store.imapEnvelopes(
      connection: id, address: "alex@example.invalid", generation: generation, session: session,
      read: .newest(count: 200, total: 1))
    let envelope = (envelopes["messages"] as? [[String: Any]])?.first
    #expect(envelope?["uid"] as? Double == 11)
    #expect(envelope?["recipients"] as? [String] == ["alex@example.invalid"])
    #expect(envelope?["sent"] as? Double == 1_759_900_000_000)
    // Each Thread id it names, and none it does not.
    #expect(envelope?["messageId"] as? String == "<reply@example.invalid>")
    #expect(envelope?["references"] as? [String] == ["<root@example.invalid>"])
    #expect(envelope?.keys.contains("inReplyTo") == false)
    #expect(envelope?["contentTypes"] as? [String] == ["multipart/mixed; boundary=b"])
    #expect(envelope?["listIds"] as? [String] == [])
    let flags = try await store.imapFlags(
      connection: id, address: "alex@example.invalid", generation: generation, session: session,
      uids: [11])
    #expect((flags["flags"] as? [[String: Any]])?.first?["flags"] as? [String] == ["\\Seen"])
    let matches = try await store.imapSearch(
      connection: id, address: "alex@example.invalid", generation: generation, session: session,
      folder: "INBOX", for: .text("Synthetic"), newest: 50)
    #expect(matches["uidValidity"] as? Double == 7 && matches["uids"] as? [Double] == [11])
    #expect(matches["total"] as? Double == 2)
    // A folder name carries no control characters.
    await #expect(throws: RegistrationError.unavailable) {
      _ = try await store.imapExamine(
        connection: id, address: "alex@example.invalid", generation: generation, session: session,
        folder: "INBOX\u{1B}")
    }
    store.imapClose(connection: id, session: session)
    let message = try await store.imapMessage(
      connection: id, address: "alex@example.invalid", generation: generation, folder: "INBOX",
      uidValidity: 7, uid: 11)
    #expect(
      message["data"] as? String
        == Data("Subject: Synthetic\r\n\r\nBody".utf8).base64EncodedString())
    let vault = SessionVault(store)
    let owner = try #require(try store.saved().product?.productAccountId)
    let access = try vault.imapMailbox(account: owner, connection: id, profile: "default")
    let original = try await access.message(folder: "INBOX", uidValidity: 7, uid: 11)
    #expect(original == Data("Subject: Synthetic\r\n\r\nBody".utf8))
    #expect(throws: PrivateInboxError.mailboxInvalidated) {
      _ = try vault.imapMailbox(account: owner, connection: id, profile: "another")
    }
    imap.failure = .changed
    await #expect(throws: PrivateInboxError.mailboxInvalidated) {
      _ = try await access.message(folder: "INBOX", uidValidity: 6, uid: 11)
    }
    imap.failure = .rejected
    await #expect(throws: ImapFailure.rejected) {
      _ = try await access.message(folder: "INBOX", uidValidity: 7, uid: 11)
    }
    imap.failure = .authentication
    let losses = LossCount(store.accessLosses(of: id))
    await #expect(throws: GmailMailboxAccess.AuthorizationFailure.grantRefused) {
      _ = try await access.message(folder: "INBOX", uidValidity: 7, uid: 11)
    }
    #expect(losses.count > 0)
    let before = losses.count
    await #expect(throws: ImapFailure.authentication) { try await vault.verify(id) }
    #expect(losses.count > before)
    imap.failure = nil
    let file = try await access.save(
      name: "report.bin", bytes: Data([0, 255]), message: "11", protecting: [])
    let url = try await store.attachmentFile(
      connection: id, address: "alex@example.invalid", generation: generation, file: file)
    #expect(try Data(contentsOf: url) == Data([0, 255]))
    try await access.discard(file)
    #expect(!FileManager.default.fileExists(atPath: url.path))
    // An opened body stays on this device until its message leaves.
    let mail = try vault.mailbox(account: owner, connection: id, profile: "default")
    let revision = try await mail.commit(
      document: "{}", expectedRevision: 0, generation: mail.generation)
    for body in ["7.11.INBOX", "7.12.INBOX"] {
      #expect(
        try await mail.cache(body, id: body, preflight: true, protectedIDs: [], revision: revision))
    }
    // A commit that conflicts removes nothing.
    await #expect(throws: PrivateInboxError.conflict) {
      try await mail.commit(
        document: "{}", expectedRevision: 0, generation: mail.generation, removing: ["7.12.INBOX"])
    }
    _ = try await mail.commit(
      document: "{}", expectedRevision: revision, generation: mail.generation,
      removing: ["7.11.INBOX", "6.12.INBOX"])
    #expect(try await mail.bodies(["7.11.INBOX", "7.12.INBOX"]) == [nil, "7.12.INBOX"])
    // The mailbox also keeps the files of a message that opened without its server.
    let plan = try await mail.save(
      name: "plan.pdf", bytes: Data([1]), message: "7.12.INBOX", protecting: [])
    #expect(try Data(contentsOf: await mail.exportURL(plan)) == Data([1]))
    try await mail.discard(plan)
    // A fetch names a folder without control characters and positive identifiers.
    for (folder, uidValidity, uid) in [
      ("INBOX\r\nA1 LOGOUT", UInt32(7), UInt32(11)), ("INBOX\u{0}", 7, 11), ("", 7, 11),
      ("INBOX", 0, 11), ("INBOX", 7, 0),
    ] {
      await #expect(throws: RegistrationError.unavailable) {
        _ = try await store.imapMessage(
          connection: id, address: "alex@example.invalid", generation: generation,
          folder: folder, uidValidity: uidValidity, uid: uid)
      }
    }
    let headers = try await store.imapHeaders(
      connection: id, address: "alex@example.invalid", generation: generation, folder: "INBOX",
      uidValidity: 7, uids: [11])
    #expect(
      (headers["messages"] as? [[String: Any]])?.first?["headers"] as? [[String: String]] == [
        ["name": "content-type", "value": "text/plain"]
      ])
    // A preflight names between one and 20 messages.
    for uids in [[], [UInt32](repeating: 11, count: 21), [0]] {
      await #expect(throws: RegistrationError.unavailable) {
        _ = try await store.imapHeaders(
          connection: id, address: "alex@example.invalid", generation: generation,
          folder: "INBOX", uidValidity: 7, uids: uids)
      }
    }

    let watching = try #require(
      try await store.imapOpen(
        connection: id, address: "alex@example.invalid", generation: generation)["session"]
        as? String)
    let idle = try await store.imapIdle(
      connection: id, address: "alex@example.invalid", generation: generation, session: watching,
      folder: "INBOX", seconds: 300)
    #expect(idle["events"] as? [String] == ["exists"])
    await #expect(throws: RegistrationError.unavailable) {
      _ = try await store.imapIdle(
        connection: id, address: "alex@example.invalid", generation: generation, session: watching,
        folder: "INBOX", seconds: 601)
    }
    store.imapClose(connection: id, session: watching)
    #expect(imap.requests().allSatisfy { $0.1 == "app-password" })
    for read in [ImapEnvelopeRead.newest(count: 201, total: 300), .uids([]), .uids([0]), .from(0)] {
      await #expect(throws: RegistrationError.unavailable) {
        _ = try await store.imapEnvelopes(
          connection: id, address: "alex@example.invalid", generation: generation,
          session: "session", read: read)
      }
    }
    await #expect(throws: RegistrationError.unavailable) {
      _ = try await store.imapFlags(
        connection: id, address: "alex@example.invalid", generation: generation,
        session: "session", uids: Array(1...201))
    }
    for (folder, criterion, newest): (String, ImapSearchCriterion, Int) in [
      ("", .text("Synthetic"), 50), ("INBOX", .text("Synthetic", fields: [.from("")]), 50),
      ("INBOX", .text("a\r\nA1 LOGOUT"), 50),
      ("INBOX", .text("", fields: [.from("a\r\nA1 LOGOUT")]), 50),
      ("INBOX", .text(String(repeating: "a", count: 201)), 50), ("INBOX", .text("Synthetic"), 0),
      ("INBOX", .text("Synthetic"), 201), ("Sent", .messageId("m1 copy@example.invalid"), 1),
      ("Sent", .messageId("m1.example.invalid"), 1),
      ("Sent", .messageId("<m1@example.invalid>"), 1),
      ("Sent", .messageId("m1@example.invalid\r\nA1 LOGOUT"), 1),
      ("Sent", .messageId(String(repeating: "a", count: 285) + "@example.invalid"), 1),
    ] {
      await #expect(throws: RegistrationError.unavailable) {
        _ = try await store.imapSearch(
          connection: id, address: "alex@example.invalid", generation: generation,
          session: "session", folder: folder, for: criterion, newest: newest)
      }
    }

    // Work from before a removal or another verification is discarded.
    await #expect(throws: PrivateInboxError.mailboxInvalidated) {
      _ = try await store.imapOpen(
        connection: id, address: "alex@example.invalid", generation: UUID().uuidString)
    }
    await #expect(throws: PrivateInboxError.mailboxInvalidated) {
      _ = try await store.imapOpen(
        connection: id, address: "other@example.invalid", generation: generation)
    }
    // A refused password asks for it again instead of reading as a transient failure.
    imap.failure = .authentication
    await #expect(throws: RegistrationError.gmailUnavailable) {
      _ = try await store.imapOpen(
        connection: id, address: "alex@example.invalid", generation: generation)
    }
    imap.failure = nil
    // A connection waiting for its password reaches no server, as a refused Gmail grant does.
    try store.markMailbox(id, access: "authorization")
    await #expect(throws: (any Error).self) {
      _ = try await access.message(folder: "INBOX", uidValidity: 7, uid: 11)
    }
    await #expect(throws: RegistrationError.gmailUnavailable) {
      _ = try await store.imapOpen(
        connection: id, address: "alex@example.invalid", generation: generation)
    }
    try await store.verifyImap(id)
    #expect(try store.saved().connection(id)?.authorizationNeeded == nil)
    #expect(store.verifiedMailboxes.contains(id))

    // Adding the same account again repairs the connection with the new password.
    _ = try await store.connectImap(
      address: "alex@example.invalid", account: account, password: "new-password", smtp: smtp,
      smtpPassword: nil)
    #expect(try store.saved().connections.count == 1)
    #expect(try store.saved().connection(id)?.credential == Data("new-password".utf8))
    #expect(
      try store.saved().connection(id)?.receipt.account == "imap:imap.example.invalid:993:alex")
  }

  // The server refuses the password, but its answer arrives after the launch stopped waiting for it.
  @Test(.timeLimit(.minutes(1))) @MainActor func aLateRefusalStillEndsAccess() async throws {
    let imap = ControlledImap()
    let (store, cleanup) = try await imapStore(imap, google: SyntheticGoogleRegistrationProvider())
    defer { cleanup() }
    let vault = SessionVault(store)
    let connected = try await store.connectImap(
      address: "alex@example.invalid",
      account: ImapAccount(host: "imap.example.invalid", port: 993, username: "alex"),
      password: "synthetic",
      smtp: SmtpAccount(host: "smtp.example.invalid", port: 465, startTLS: false, username: "alex"),
      smtpPassword: nil)
    let id = try #require(connected["connection"] as? String)
    let access = store.accessLosses(of: id), losses = LossCount(access)
    imap.refusedUsername = "alex"
    var held: CheckedContinuation<Void, Never>?
    imap.duringVerify = { await withCheckedContinuation { held = $0 } }
    let launch = Task { try await vault.verify(id, bounded: true) }
    try await waitUntil { held != nil }
    await vault.gate.interruptingProviders {}
    await #expect(throws: URLError.self) { try await launch.value }
    #expect(losses.count == 0)
    try #require(held).resume()
    try await waitUntil { losses.count > 0 }
    #expect(losses.count == 1)
  }

  // A session answers one command at a time, only for the connection generation that opened it, and
  // closes when that generation changes, when it stays unused, or when TypeScript closes it.
  @Test @MainActor func imapSessionsStayWithTheirConnectionGeneration() async throws {
    let imap = ControlledImap()
    let (store, cleanup) = try await imapStore(imap, google: SyntheticGoogleRegistrationProvider())
    defer { cleanup() }
    let address = "alex@example.invalid"
    let account = try ImapAccount(host: "imap.example.invalid", port: 993, username: "alex")
    let smtp = try SmtpAccount(
      host: "smtp.example.invalid", port: 465, startTLS: false, username: "alex")
    let id = try #require(
      try await store.connectImap(
        address: address, account: account, password: "app-password", smtp: smtp,
        smtpPassword: nil)["connection"] as? String)
    var generation = store.mailboxGeneration(id).uuidString
    func open() async throws -> String {
      try #require(
        try await store.imapOpen(connection: id, address: address, generation: generation)[
          "session"]
          as? String)
    }
    func list(_ session: String, connection: String? = nil, address other: String? = nil)
      async throws
    {
      _ = try await store.imapListFolders(
        connection: connection ?? id, address: other ?? address, generation: generation,
        session: session)
    }
    func settled(_ sessions: [ControlledImapSession]) async throws {
      try await waitUntil { sessions.allSatisfy(\.closed) }
    }

    // An unused session closes by itself.
    store.imapSessionLimits.idle = .milliseconds(30)
    _ = try await open()
    try await waitUntil { store.imapHandles.isEmpty }
    try await settled(imap.sessions())
    store.imapSessionLimits.idle = .seconds(60)

    let session = try await open()
    await #expect(throws: PrivateInboxError.mailboxInvalidated) {
      try await list(session, connection: "another-connection")
    }
    await #expect(throws: PrivateInboxError.mailboxInvalidated) {
      try await list(session, address: "other@example.invalid")
    }
    await #expect(throws: PrivateInboxError.mailboxInvalidated) { try await list("unknown") }

    // Organizing names one message by its UID in the folder the session selected; a move answers
    // where COPYUID says the message went, a copy without a receipt answers nothing.
    #expect(
      try await store.imapSelect(
        connection: id, address: address, generation: generation, session: session, folder: "INBOX"
      )["uidValidity"] as? Double == 7)
    let flags = try await store.imapFlags(
      connection: id, address: address, generation: generation, session: session, uids: [11])
    #expect((flags["flags"] as? [[String: Any]])?.first?["uid"] as? Double == 11)
    #expect(
      try await store.imapStore(
        connection: id, address: address, generation: generation, session: session, uid: 11,
        flag: .seen, set: true
      ).isEmpty)
    let moved = try await store.imapMove(
      connection: id, address: address, generation: generation, session: session, uid: 11,
      destination: "Archive")
    #expect(moved["uidValidity"] as? Double == 9 && moved["uid"] as? Double == 21)
    #expect(
      try await store.imapCopy(
        connection: id, address: address, generation: generation, session: session, uid: 11,
        destination: "Archive"
      ).isEmpty)
    #expect(
      try await store.imapExpunge(
        connection: id, address: address, generation: generation, session: session, uid: 11
      ).isEmpty)
    let organized = try #require(imap.sessions().last)
    #expect(
      organized.commands == [
        "select INBOX", "flags [11]", "store 11 seen true", "move 11 Archive", "copy 11 Archive",
        "expunge 11",
      ])
    // A request without a folder name or a positive UID reaches no server.
    let invalid: [@MainActor () async throws -> [String: Any]] = [
      {
        try await store.imapSelect(
          connection: id, address: address, generation: generation, session: session, folder: "")
      },
      {
        try await store.imapFlags(
          connection: id, address: address, generation: generation, session: session, uids: [])
      },
      {
        try await store.imapFlags(
          connection: id, address: address, generation: generation, session: session,
          uids: [UInt32](repeating: 11, count: 201))
      },
      {
        try await store.imapFlags(
          connection: id, address: address, generation: generation, session: session, uids: [0])
      },
      {
        try await store.imapStore(
          connection: id, address: address, generation: generation, session: session, uid: 0,
          flag: .seen, set: true)
      },
      {
        try await store.imapMove(
          connection: id, address: address, generation: generation, session: session, uid: 11,
          destination: "")
      },
      {
        try await store.imapCopy(
          connection: id, address: address, generation: generation, session: session, uid: 0,
          destination: "Archive")
      },
      {
        try await store.imapExpunge(
          connection: id, address: address, generation: generation, session: session, uid: 0)
      },
    ]
    for request in invalid {
      await #expect(throws: RegistrationError.unavailable) { _ = try await request() }
    }
    #expect(organized.commands.count == 6)

    // One command at a time: another is refused while the first waits for the server. Closing the
    // session answers the waiting command at once, before the server replies.
    func holding() async throws -> (String, Task<Void, any Error>, ControlledImapSession) {
      imap.holdFolders = true
      defer { imap.holdFolders = false }
      let held = try await open()
      let listing = Task { try await list(held) }
      let waiting = try #require(imap.sessions().last)
      try await waitUntil { waiting.waiting }
      return (held, listing, waiting)
    }
    var (held, listing, waiting) = try await holding()
    await #expect(throws: RegistrationError.unavailable) {
      _ = try await store.imapCapabilities(
        connection: id, address: address, generation: generation, session: held)
    }
    store.imapClose(connection: id, session: held)
    await #expect(throws: PrivateInboxError.mailboxInvalidated) { try await listing.value }
    #expect(waiting.waiting)
    waiting.release()
    try await settled([waiting])
    await #expect(throws: PrivateInboxError.mailboxInvalidated) { try await list(held) }

    // Closing a session in IDLE answers the wait at once and ends it.
    let watching = try await open()
    let wait = Task {
      _ = try await store.imapIdle(
        connection: id, address: address, generation: generation, session: watching,
        folder: "Archive", seconds: 600)
    }
    let idling = try #require(imap.sessions().last)
    try await waitUntil { idling.waiting }
    store.imapClose(connection: id, session: watching)
    await #expect(throws: PrivateInboxError.mailboxInvalidated) { try await wait.value }
    try await settled([idling])
    #expect(!idling.waiting)

    // A session open too long closes too, even with a command waiting; so does `session`.
    (held, listing, waiting) = try await holding()
    store.imapSessionLimits.lifetime = .zero
    store.closeStaleImapSessions()
    await #expect(throws: PrivateInboxError.mailboxInvalidated) { try await listing.value }
    waiting.release()
    try await settled([waiting])
    store.imapSessionLimits.lifetime = .seconds(900)

    // At most four per connection; a new connection generation closes them all.
    for _ in 0..<4 { _ = try await open() }
    let logins = imap.sessions().count
    await #expect(throws: RegistrationError.unavailable) { _ = try await open() }
    #expect(imap.sessions().count == logins)
    _ = try await store.connectImap(
      address: address, account: account, password: "app-password", smtp: smtp, smtpPassword: nil)
    #expect(store.imapHandles.isEmpty)
    try await settled(imap.sessions())
    await #expect(throws: PrivateInboxError.mailboxInvalidated) { try await list(session) }
    generation = store.mailboxGeneration(id).uuidString

    // Signing out of mailbox access closes sessions, and so does removing the connection.
    try await list(try await open())
    store.forgetMailboxAccess()
    #expect(store.imapHandles.isEmpty)
    try await store.verifyImap(id)
    generation = store.mailboxGeneration(id).uuidString
    _ = try await open()
    try await store.forgetConnection(id)
    #expect(store.imapHandles.isEmpty)
    try await settled(imap.sessions())
  }

  // Secure Mail Transport: a server that answers in plaintext on the IMAPS port is never logged in
  // to; the real SwiftMail engine fails before any credential is sent.
  @Test func searchFieldsReadOnlyDaysThatExist() {
    #expect(
      ImapSearchField(field: "since", value: "2026-10-01")
        == .since(Date(timeIntervalSince1970: 1_790_812_800)))
    #expect(ImapSearchField(field: "from", value: "anna") == .from("anna"))
    for (field, value) in [
      ("since", "2026-02-30"), ("before", "2026-13-01"), ("since", "2026-1-01"),
      ("before", "2026/10/01"), ("since", "2026-10-01T00:00"), ("after", "2026-10-01"),
      ("since", "2501-01-01"), ("before", "1899-12-31"),
    ] {
      #expect(ImapSearchField(field: field, value: value) == nil)
    }
  }

  @Test func swiftMailRefusesAPlaintextServer() async throws {
    let received = ReceivedBytes()
    let listener = try NWListener(using: .tcp, on: .any)
    listener.newConnectionHandler = { connection in
      connection.start(queue: .global())
      connection.send(
        content: Data("* OK IMAP4rev1 plaintext\r\n".utf8), completion: .contentProcessed { _ in })
      @Sendable func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, done, _ in
          if let data { received.append(data) }
          if !done { receive() }
        }
      }
      receive()
    }
    let ready = AsyncStream<UInt16> { continuation in
      listener.stateUpdateHandler = { state in
        if case .ready = state { continuation.yield(listener.port?.rawValue ?? 0) }
      }
    }
    listener.start(queue: .global())
    defer { listener.cancel() }
    var iterator = ready.makeAsyncIterator()
    let port = try #require(await iterator.next())
    // Endpoint review never accepts a loopback address; only a saved record could carry one.
    let local = try JSONDecoder().decode(
      ImapAccount.self,
      from: Data(#"{"host":"127.0.0.1","port":\#(port),"username":"alex"}"#.utf8))
    await #expect(throws: ImapFailure.insecure) {
      try await SwiftMailImap().verify(local, password: "app-password")
    }
    #expect(received.data().range(of: Data("app-password".utf8)) == nil)
    #expect(received.data().range(of: Data("LOGIN".utf8)) == nil)
  }

  // The integration runner trusts its own synthetic CA only on its owned simulator. This exercises
  // the unchanged native engine and verified TLS, rather than an ImapProvider substitute.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["UNWIRED_IMAP_TLS_TEST_PORT"] != nil))
  func swiftMailReadsVerifiedTLSAndBoundsBodies() async throws {
    let port = try #require(
      Int(ProcessInfo.processInfo.environment["UNWIRED_IMAP_TLS_TEST_PORT"] ?? ""))
    let account = try JSONDecoder().decode(
      ImapAccount.self,
      from: Data(#"{"host":"localhost","port":\#(port),"username":"synthetic"}"#.utf8))
    let provider = hostedImap
    try await provider.verify(account, password: hostedImapPassword)
    let mismatchedHost = try JSONDecoder().decode(
      ImapAccount.self,
      from: Data(#"{"host":"127.0.0.1","port":\#(port),"username":"synthetic"}"#.utf8))
    await #expect(throws: ImapFailure.insecure) {
      try await provider.verify(mismatchedHost, password: hostedImapPassword)
    }
    await #expect(throws: ImapFailure.authentication) {
      try await provider.verify(account, password: "refused")
    }
    // One session lists every folder with its LIST attributes, and the server's capabilities.
    func listed(_ account: ImapAccount) async throws -> (ImapListing, [String]) {
      let session = try await provider.open(account, password: hostedImapPassword)
      do {
        let result = (try await session.folders(), try await session.capabilities())
        await session.close()
        return result
      } catch {
        await session.close()
        throw error
      }
    }
    let (listing, capabilities) = try await listed(account)
    let folders = listing.folders
    // swift-nio-imap reports any ASCII case of INBOX as `INBOX`.
    #expect(folders.map(\.name) == ["INBOX", "Archive", "ınbox", "Primary"])
    #expect(
      folders.map(\.attributes) == [
        ["\\HasNoChildren"], ["\\HasNoChildren", "\\Archive"], ["\\HasNoChildren"],
        ["\\HasNoChildren", "\\Inbox"],
      ])
    #expect(folders.allSatisfy { $0.delimiter == "/" })
    #expect(Set(capabilities.map { $0.uppercased() }).isSuperset(of: ["MOVE", "UIDPLUS", "IDLE"]))
    let overflowing = try JSONDecoder().decode(
      ImapAccount.self,
      from: Data(#"{"host":"localhost","port":\#(port),"username":"many-folders"}"#.utf8))
    await #expect(throws: RegistrationError.unavailable) { _ = try await listed(overflowing) }
    let atLimit = try JSONDecoder().decode(
      ImapAccount.self,
      from: Data(#"{"host":"localhost","port":\#(port),"username":"folder-limit"}"#.utf8))
    await #expect(throws: RegistrationError.unavailable) { _ = try await listed(atLimit) }
    let full = try JSONDecoder().decode(
      ImapAccount.self,
      from: Data(#"{"host":"localhost","port":\#(port),"username":"folders-at-limit"}"#.utf8))
    #expect(try await listed(full).0.folders.count == 1_000)
    let undiscovered = try JSONDecoder().decode(
      ImapAccount.self,
      from: Data(#"{"host":"localhost","port":\#(port),"username":"namespace-failure"}"#.utf8))
    await #expect(throws: (any Error).self) { _ = try await listed(undiscovered) }
    let namespaced = try JSONDecoder().decode(
      ImapAccount.self,
      from: Data(#"{"host":"localhost","port":\#(port),"username":"namespaced"}"#.utf8))
    let (shared, sharedCapabilities) = try await listed(namespaced)
    #expect(shared.folders.map(\.name) == ["INBOX", "Archive", "ınbox", "Primary", "Shared/Team"])
    // SwiftMail skips a refused LIST of another user's or a shared namespace without saying so.
    #expect(shared.skippable == ["Shared", "Shared/*"])
    func refusing(_ user: String) async throws -> ImapListing {
      try await listed(
        try JSONDecoder().decode(
          ImapAccount.self,
          from: Data(#"{"host":"localhost","port":\#(port),"username":"\#(user)"}"#.utf8))
      ).0
    }
    let unshared = try await refusing("shared-wildcard")
    #expect(unshared.folders.map(\.name) == ["INBOX", "Archive", "ınbox", "Primary"])
    #expect(unshared.skippable == ["Shared", "Shared/*"])
    let rootless = try await refusing("shared-root")
    #expect(rootless.folders.map(\.name) == shared.folders.map(\.name))
    #expect(rootless.skippable == ["Shared", "Shared/*"])
    // The listed root `~` also matches the refused `~*`.
    let tilde = try await refusing("tilde")
    #expect(tilde.folders.map(\.name).last == "~")
    #expect(tilde.skippable == ["~", "~*"])
    // A re-login between LIST commands that changes the namespaces refuses the listing.
    await #expect(throws: RegistrationError.unavailable) {
      _ = try await refusing("namespace-shift")
    }
    #expect(
      Set(sharedCapabilities.map { $0.uppercased() }).isDisjoint(with: ["MOVE", "UIDPLUS", "IDLE"]))
    // One session examines folders and reads their envelopes and flags, as a synchronization
    // does.
    let reading = try await provider.open(account, password: hostedImapPassword)
    do {
      #expect(
        try await reading.examine("INBOX")
          == ImapSelection(uidValidity: 7, uidNext: 12, messages: 1))
      let newest = try await reading.envelopes(.newest(count: 200, total: 1))
      #expect(newest.map(\.uid) == [11] && newest.first?.subject == "Controlled IMAP")
      // The envelope's own date, an hour before INTERNALDATE.
      #expect(newest.first.map { $0.received - ($0.sent ?? 0) } == 3_600_000)
      // To with its group's member, Cc and Bcc, in order.
      #expect(
        newest.first?.recipients == [
          "maya@example.invalid", "ben@example.invalid", "MAYA@example.invalid",
          "secret@example.invalid",
        ])
      // Both reads preserve the order of the IDs in the folded References field.
      #expect(newest.first?.messageId == "<controlled@example.invalid>")
      #expect(newest.first?.inReplyTo == "<parent@example.invalid>")
      let references = ["<root@example.invalid>", "<parent@example.invalid>"]
      #expect(newest.first?.references == references)
      #expect(try await reading.envelopes(.uids([11])).first?.references == references)
      // Its top-level Content-Type, unfolded, from the same read, which mail-core reads an
      // attachment from.
      #expect(
        newest.first?.contentTypes.map {
          $0.hasPrefix("Multipart/Mixed;") && $0.contains("boundary=\"mixed\"")
        } == [true])
      let plain = try #require(try await reading.envelopes(.uids([12])).first)
      #expect(plain.contentTypes == ["text/plain; charset=utf-8"])
      // Its address is only the first of two, which a Mail Rule must know.
      #expect(plain.address == "sender@example.invalid" && plain.severalSenders)
      #expect(newest.map(\.severalSenders) == [false])
      #expect(RegistrationStore.envelopeReply(plain)["severalSenders"] as? Bool == true)
      #expect(
        RegistrationStore.envelopeReply(plain)["references"] as? [String] == [
          "<.bad@example.invalid>", "<root@example.invalid>", "<parent@example.invalid>",
        ])
      // Its List-Id fields, unfolded, from the same read, which mail-core reads its list from.
      #expect(newest.map(\.listIds) == [[]])
      #expect(plain.listIds == ["Weekly news <news.example.invalid>"])
      // A References field past the MIME header budget, or past the session's literal limit, drops
      // the read and its connection; the folder is examined again and the envelope read without
      // its fields, so the message still arrives.
      for uid: UInt32 in [15, 16] {
        let fallback = try await reading.envelopes(.uids([uid]))
        #expect(fallback.map(\.messageId) == ["<controlled@example.invalid>"])
        #expect(fallback.first?.references == [])
        #expect(fallback.first?.contentTypes == [])
        #expect(fallback.map { $0.listIds == nil } == [true])
      }
      #expect(try await reading.flags([11]) == [11: ["\\Flagged"]])
      // A large folder whose UIDNEXT has not moved is read by its known flags alone.
      #expect(
        try await reading.examine("Large")
          == ImapSelection(uidValidity: 7, uidNext: 512, messages: 500))
      #expect(try await reading.flags([511]) == [511: ["\\Flagged"]])
      // Expunged arrivals advance UIDNEXT too: they are read by UID, never by sequence number,
      // which the server rejects. `UID 12:*` still names the newest message, below 12.
      #expect(
        try await reading.examine("Sparse")
          == ImapSelection(uidValidity: 7, uidNext: 402, messages: 1))
      #expect(try await reading.envelopes(.from(12)).map(\.uid) == [11])
      await reading.close()
    } catch {
      await reading.close()
      throw error
    }
    // The server answers one named message with unsolicited replies without end: the read is
    // refused past its limit, without waiting for SwiftMail's command timeout.
    let flooded = try await provider.open(account, password: hostedImapPassword)
    _ = try await flooded.examine("INBOX")
    await #expect(throws: ImapFailure.tooLarge) { _ = try await flooded.flags([14]) }
    await flooded.close()
    let raw = try await provider.message(
      account, password: hostedImapPassword, folder: "INBOX", uidValidity: 7, uid: 11,
      limit: RegistrationStore.imapMessageLimit)
    #expect(String(decoding: raw, as: UTF8.self).hasSuffix("Controlled body\r\n"))
    // Prefetch's preflight reads only the MIME header fields, unfolded, and no body.
    let described = try await provider.headers(
      account, password: hostedImapPassword, folder: "INBOX", uidValidity: 7, uids: [11])
    #expect(
      described == [
        ImapHeaders(
          uid: 11,
          fields: [ImapHeaderField(name: "content-type", value: "text/plain; charset=utf-8")])
      ])
    await #expect(throws: ImapFailure.changed) {
      _ = try await provider.headers(
        account, password: hostedImapPassword, folder: "INBOX", uidValidity: 8, uids: [11])
    }
    // The server declares a header literal beyond its bound and sends none of it: the
    // read is refused before buffering, without waiting for SwiftMail's command timeout.
    await #expect(throws: ImapFailure.tooLarge) {
      _ = try await provider.headers(
        account, password: hostedImapPassword, folder: "INBOX", uidValidity: 7, uids: [12])
    }
    // Header fields that may belong to another message are refused, so none is read as having none.
    await #expect(throws: ImapFailure.tooLarge) {
      _ = try await provider.headers(
        account, password: hostedImapPassword, folder: "INBOX", uidValidity: 7, uids: [18])
    }
    // Two header literals within their bound that together exceed one reply's budget: the
    // second declaration is refused before its bytes, which the server never sends.
    await #expect(throws: ImapFailure.tooLarge) {
      _ = try await provider.headers(
        account, password: hostedImapPassword, folder: "INBOX", uidValidity: 7, uids: [14])
    }
    await #expect(throws: ImapFailure.changed) {
      _ = try await provider.message(
        account, password: hostedImapPassword, folder: "INBOX", uidValidity: 8, uid: 11,
        limit: RegistrationStore.imapMessageLimit)
    }
    // SwiftMail reports zero when the server's EXAMINE omits UIDVALIDITY. Neither metadata nor
    // bodies may be fetched or cached under that unestablished identity.
    let unidentified = try await provider.open(account, password: hostedImapPassword)
    await #expect(throws: ImapFailure.changed) { _ = try await unidentified.examine("NoValidity") }
    await unidentified.close()
    await #expect(throws: ImapFailure.rejected) {
      _ = try await provider.message(
        account, password: hostedImapPassword, folder: "NoValidity", uidValidity: 7, uid: 11,
        limit: RegistrationStore.imapMessageLimit)
    }
    // The server lies in RFC822.SIZE, declares an oversized BODY[], and sends no body bytes.
    // Without the parser bound this waits for SwiftMail's command timeout.
    do {
      _ = try await provider.message(
        account, password: hostedImapPassword, folder: "INBOX", uidValidity: 7, uid: 12,
        limit: RegistrationStore.imapMessageLimit)
      Issue.record("Expected the oversized wire declaration to fail")
    } catch {
      #expect(String(reflecting: Swift.type(of: error)).hasSuffix("IMAPDecoderError"))
    }
    func fixtureAccount(_ user: String) throws -> ImapAccount {
      try JSONDecoder().decode(
        ImapAccount.self,
        from: Data(#"{"host":"localhost","port":\#(port),"username":"\#(user)"}"#.utf8))
    }
    for (user, failure) in [
      ("wrong-source", ImapFailure.missing), ("wrong-section", .rejected),
      ("duplicate-source", .rejected), ("split-source", .tooLarge),
      ("repeated-group", .rejected), ("short-source", .rejected),
      ("endless-source", .tooLarge),
    ] {
      await #expect(throws: failure) {
        _ = try await provider.message(
          try fixtureAccount(user), password: hostedImapPassword, folder: "INBOX",
          uidValidity: 7, uid: 11, limit: RegistrationStore.imapMessageLimit)
      }
    }
    do {
      _ = try await provider.message(
        try fixtureAccount("oversized-group"), password: hostedImapPassword, folder: "INBOX",
        uidValidity: 7, uid: 11, limit: RegistrationStore.imapMessageLimit)
      Issue.record("Expected a second full-message declaration to fail before its payload")
    } catch {
      #expect(String(reflecting: Swift.type(of: error)).hasSuffix("IMAPDecoderError"))
    }
    let fullSource = try await provider.message(
      try fixtureAccount("full-size"), password: hostedImapPassword, folder: "INBOX",
      uidValidity: 7, uid: 11, limit: RegistrationStore.imapMessageLimit)
    try #require(fullSource.count == RegistrationStore.imapMessageLimit)
    for window in 0..<40 {
      #expect(fullSource[window * 1024 * 1024] == UInt8(window))
    }
    // Seznam Email reports a few bytes too few for a message with nested multipart sections (#4902).
    // The whole source is read, also when the extra bytes cross into the next range.
    let understated = try await provider.message(
      try fixtureAccount("understated-source"), password: hostedImapPassword, folder: "INBOX",
      uidValidity: 7, uid: 11, limit: RegistrationStore.imapMessageLimit)
    #expect(understated == raw)
    let crossing = try await provider.message(
      try fixtureAccount("understated-window"), password: hostedImapPassword, folder: "INBOX",
      uidValidity: 7, uid: 11, limit: RegistrationStore.imapMessageLimit)
    #expect(crossing == Data(repeating: 0, count: 1024 * 1024) + Data([1, 1]))
    // The server sends a source's first bytes and then nothing. Cancelling the read closes its
    // session at once, long before SwiftMail's command timeout; the fixture records the close.
    let read = Task {
      try await provider.message(
        try fixtureAccount("stalled-source"), password: hostedImapPassword, folder: "INBOX",
        uidValidity: 7, uid: 11, limit: RegistrationStore.imapMessageLimit)
    }
    // The probe's Inbox holds a message once the stalled transfer has started.
    let probe = try await provider.open(
      try fixtureAccount("stalled-probe"), password: hostedImapPassword)
    let deadline = ContinuousClock.now + .seconds(60)
    var started = false
    while !started, ContinuousClock.now < deadline {
      started = try await probe.examine("INBOX").messages > 0
      if !started { try await Task.sleep(for: .milliseconds(50)) }
    }
    await probe.close()
    if !started { read.cancel() }
    try #require(started)
    let cancelled = ContinuousClock.now
    read.cancel()
    await #expect(throws: CancellationError.self) { _ = try await read.value }
    #expect(ContinuousClock.now - cancelled < .seconds(3))
    // Refusal closes its session and leaves later independent work usable.
    try await provider.verify(account, password: hostedImapPassword)
  }
}

extension PrivateInboxTests {
  // Organizing, server search and IDLE through the unchanged engine over verified TLS, including
  // servers without MOVE, and without MOVE and UIDPLUS.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["UNWIRED_IMAP_TLS_TEST_PORT"] != nil))
  func swiftMailOrganizesSearchesAndWaitsOverVerifiedTLS() async throws {
    let port = try #require(
      Int(ProcessInfo.processInfo.environment["UNWIRED_IMAP_TLS_TEST_PORT"] ?? ""))
    func account(_ user: String) throws -> ImapAccount {
      try JSONDecoder().decode(
        ImapAccount.self,
        from: Data(#"{"host":"localhost","port":\#(port),"username":"\#(user)"}"#.utf8))
    }
    let provider = hostedImap
    let synthetic = try account("synthetic")
    let password = hostedImapPassword
    // TypeScript runs each organizing step in a session of its own.
    func organize(
      _ user: String = "synthetic", _ work: (any ImapSession) async throws -> Void
    ) async throws {
      let session = try await provider.open(try account(user), password: password)
      do {
        try await work(session)
      } catch {
        await session.close()
        throw error
      }
      await session.close()
    }
    try await organize { session in
      #expect(try await session.select("INBOX") == 7)
      #expect(try await session.flags([11]).keys.sorted() == [11])
      // A missing UID cannot target a different message.
      #expect(try await session.flags([13]).isEmpty)
      for flag in [ImapStoredFlag.seen, .flagged] {
        for set in [true, false] { try await session.store(11, flag: flag, set: set) }
      }
      #expect(try await session.move(11, to: "Archive") == ImapCopy(uidValidity: 9, uid: 21))
    }
    await #expect(throws: ImapFailure.missing) {
      try await organize { _ = try await $0.select("Gone") }
    }
    await #expect(throws: ImapFailure.changed) {
      try await organize { _ = try await $0.select("NoValidity") }
    }
    // MOVE's tagged failure can follow partial completion, with or without a mapping, and a
    // connection lost after the change was sent may have applied it.
    for destination in ["Missing", "Partial", "Drop"] {
      await #expect(throws: ImapFailure.interrupted) {
        try await organize { session in
          _ = try await session.select("INBOX")
          _ = try await session.move(11, to: destination)
        }
      }
    }
    // Without MOVE, UIDPLUS returns the copy receipt before deletion; resumption reuses that
    // receipt, finds the copy and deletes only the source.
    try await organize("no-move") { session in
      _ = try await session.select("INBOX")
      #expect(try await session.copy(11, to: "Unmapped") == nil)
      await #expect(throws: ImapFailure.unsupported) {
        _ = try await session.move(11, to: "Archive")
      }
      #expect(try await session.copy(11, to: "Archive") == ImapCopy(uidValidity: 9, uid: 22))
    }
    await #expect(throws: ImapFailure.interrupted) {
      try await organize("no-move") { session in
        _ = try await session.select("INBOX")
        _ = try await session.copy(11, to: "DropCopy")
      }
    }
    try await organize("no-move") { session in
      #expect(try await session.select("Archive") == 9)
      #expect(try await session.flags([22]).keys.sorted() == [22])
      #expect(try await session.flags([23]).isEmpty)
      #expect(try await session.select("INBOX") == 7)
      try await session.store(11, flag: .deleted, set: true)
      try await session.expunge(11)
    }
    // Without MOVE or UIDPLUS, SwiftMail refuses before sending anything.
    try await organize("namespaced") { session in
      _ = try await session.select("INBOX")
      await #expect(throws: ImapFailure.unsupported) {
        _ = try await session.move(11, to: "Archive")
      }
      await #expect(throws: ImapFailure.unsupported) { try await session.expunge(11) }
    }

    // A session's search examines the folder; one the server no longer selects is refused.
    let searching = try await provider.open(synthetic, password: password)
    do {
      #expect(
        try await searching.search("INBOX", for: .text("Controlled"), newest: 50)
          == ImapMatches(uidValidity: 7, uids: [11], total: 1))
      await #expect(throws: ImapFailure.missing) {
        _ = try await searching.search("Gone", for: .text("Controlled"), newest: 50)
      }
      // A query's fields reach the server as its own search keys beside the text, and a query of
      // fields it cannot search reads every message.
      let october = try #require(ImapSearchField(field: "since", value: "2026-10-01"))
      let second = try #require(ImapSearchField(field: "before", value: "2026-10-02"))
      #expect(
        try await searching.search(
          "INBOX", for: .text("Fields", fields: [.from("anna"), october, second]), newest: 50
        ).uids == [11])
      #expect(try await searching.search("INBOX", for: .text(""), newest: 50).uids == [11])
      await searching.close()
    } catch {
      await searching.close()
      throw error
    }
    // A compressed ESEARCH range yields only the newest bounded window, without expanding
    // billions of identifiers supplied by an untrusted server, and its envelopes alone are read.
    let largeSearch = try await provider.open(try account("large-search"), password: password)
    do {
      let matches = try await largeSearch.search("INBOX", for: .text("Controlled"), newest: 50)
      #expect(matches.uids == Array((3_999_999_951...4_000_000_000).reversed()))
      #expect(matches.total == 4_000_000_000)
      let older = try await largeSearch.search(
        "INBOX", for: .text("Controlled"), newest: 50, below: matches.uids.last)
      #expect(older.uids == Array((3_999_999_901...3_999_999_950).reversed()))
      #expect(older.total == 3_999_999_950)
      #expect(try await largeSearch.envelopes(.uids(matches.uids)).map(\.uid) == [4_000_000_000])
      await largeSearch.close()
    } catch {
      await largeSearch.close()
      throw error
    }
    // A history page searches bounded UID windows newest first, keeps `limit` of them and resumes
    // below the oldest it kept; a billions-wide reported range is clamped to the window.
    let page = try await provider.history(
      try account("history"), password: password,
      request: ImapHistoryRequest(folder: "INBOX", above: 1, below: nil, limit: 2, known: [5, 11]))
    #expect(page.uidValidity == 7 && page.uidNext == 12 && page.total == 1)
    // The server also sends flags nobody asked for, of UID 3 and of requested messages (#4691). The
    // first stays out of the page, and each requested message arrives once and whole, with its
    // latest flags.
    let references = ["<root@example.invalid>", "<parent@example.invalid>"]
    func whole(_ messages: [ImapEnvelope]) -> Bool {
      messages.map(\.uid) == [7, 11]
        && messages.map(\.flags) == [["\\Flagged"], ["\\Seen"]]
        && messages.allSatisfy { $0.subject == "Controlled IMAP" && $0.references == references }
    }
    #expect(whole(page.messages))
    #expect(page.below == 7 && page.present == [11])
    // So do the other reads.
    try await organize("history") { session in
      _ = try await session.examine("INBOX")
      #expect(whole(try await session.envelopes(.uids([7, 11]))))
      #expect(whole(try await session.envelopes(.newest(count: 2, total: 2))))
      #expect(try await session.flags([11]) == [11: ["\\Seen"]])
    }
    let described = try await provider.headers(
      try account("history"), password: password, folder: "INBOX", uidValidity: 7, uids: [11])
    #expect(described.map(\.uid) == [11] && described.first?.fields.count == 1)
    let raw = try await provider.message(
      try account("history"), password: password, folder: "INBOX", uidValidity: 7, uid: 11,
      limit: RegistrationStore.imapMessageLimit)
    #expect(String(decoding: raw, as: UTF8.self).hasSuffix("Controlled body\r\n"))
    await #expect(throws: ImapFailure.missing) {
      _ = try await provider.history(
        try account("history"), password: password,
        request: ImapHistoryRequest(folder: "Gone", above: 1, below: nil, limit: 2, known: []))
    }

    // IDLE reports the Inbox's new mail at once and ends quietly at its bound in the same session;
    // closing the session ends a wait in progress.
    let watching = try await provider.open(synthetic, password: password)
    #expect(try await watching.idle(folder: "INBOX", seconds: 30) == ["exists"])
    #expect(try await watching.idle(folder: "Quiet", seconds: 1) == [])
    // Events sent after the bound's DONE still reach the wait, and the session stays open.
    #expect(try await watching.idle(folder: "Late", seconds: 1) == ["alert", "exists"])
    let wait = Task { try await watching.idle(folder: "Quiet", seconds: 30) }
    try await Task.sleep(for: .milliseconds(500))
    let closing = ContinuousClock.now
    await watching.close()
    await #expect(throws: ImapFailure.offline) { _ = try await wait.value }
    #expect(ContinuousClock.now - closing < .seconds(5))

    // Closing a session while its command waits for the server's reply ends the TLS connection
    // at once, without the reply or SwiftMail's command timeout. The fixture never answers Held's
    // SELECT, and the probe sees one message while that connection stays open.
    let probe = try await provider.open(try account("held-probe"), password: password)
    func holding(_ open: Bool, until deadline: ContinuousClock.Instant) async throws -> Bool {
      while ContinuousClock.now < deadline {
        let seen = try await probe.examine("INBOX").messages > 0
        if seen == open { return ContinuousClock.now <= deadline }
        try await Task.sleep(for: .milliseconds(50))
      }
      return false
    }
    let holder = try await provider.open(synthetic, password: password)
    let held = Task { try await holder.select("Held") }
    let started = try await holding(true, until: .now + .seconds(60))
    // The connection must be gone within 3 seconds of the close starting.
    let deadline = ContinuousClock.now + .seconds(3)
    await holder.close()
    await #expect(throws: (any Error).self) { _ = try await held.value }
    let ended = try await holding(false, until: deadline)
    await probe.close()
    #expect(started)
    #expect(ended)
  }
}

private final class ReceivedBytes: @unchecked Sendable {
  private let lock = NSLock()
  private var bytes = Data()
  func append(_ data: Data) { lock.withLock { bytes.append(data) } }
  func data() -> Data { lock.withLock { bytes } }
}
