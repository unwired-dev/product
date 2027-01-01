import Foundation
import Testing

@testable import PrivateInbox

// Only HTTP responses are controlled; the production adapter builds and decodes each request.
private final class MicrosoftHTTPProbe: @unchecked Sendable {
  private let lock = NSLock()
  private var captured: [URLRequest] = []
  func record(_ request: URLRequest) {
    lock.lock()
    defer { lock.unlock() }
    captured.append(request)
  }
  func requests() -> [URLRequest] {
    lock.lock()
    defer { lock.unlock() }
    return captured
  }
}
private final class ControlledMicrosoftHTTP: URLProtocol, @unchecked Sendable {
  static let probe = MicrosoftHTTPProbe()
  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    Self.probe.record(request)
    let url = request.url!
    // A request that cannot leave this device, as without a network.
    if request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-offline" {
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
      return
    }
    let denied = request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-denied"
    let body: String
    if url.path.hasSuffix("/token") {
      body =
        #"{"access_token":"synthetic-access","refresh_token":"synthetic-refresh","expires_in":3600,"scope":"User.Read Mail.Read"}"#
    } else if url.path == "/v1.0/me" {
      body =
        #"{"id":"synthetic-microsoft","mail":"casey@example.invalid","userPrincipalName":"casey@example.invalid"}"#
    } else {
      body = #"{"id":"synthetic-inbox"}"#
    }
    let response = HTTPURLResponse(
      url: url, statusCode: denied ? 403 : 200,
      httpVersion: "HTTP/1.1", headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

// A controlled Microsoft authorization and Graph mailbox.
@MainActor final class SyntheticMicrosoftMailProvider: MicrosoftMailProvider {
  var subject = "synthetic-microsoft-account"
  var address = "casey@example.invalid"
  var scopes: Set<String> = ["Mail.Read", "User.Read", "offline_access"]
  var mailboxAvailable = true
  var refreshFailure: (any Error)?
  var hints: [String?] = []
  // The mailbox settings grant each sign-in asked for.
  var settings: [MailboxSettingsAccess?] = []
  var grantsSettings = true
  // The settings grant Microsoft returns, when it differs from the one asked for.
  var grantedSettings: MailboxSettingsAccess?
  var refreshes = 0
  // The credential each refresh renewed.
  var refreshed: [Data] = []
  var graphRequests: [URL] = []
  // Writes as Graph receives them: method, URL and JSON body.
  var graphWrites: [(method: String, url: String, body: [String: Any])] = []
  // Messages sendMail received: URL and base64 MIME body. `sendReply` answers each, or throws as
  // a request interrupted after it started.
  var graphSends: [(url: String, body: Data)] = []
  var sendReply: () throws -> (Int, Data) = { (202, Data()) }
  // Answers every Graph request in place of the replies above when set: method, URL and body.
  var graphReply: ((String, URL, Data?) throws -> (Int, Data))?
  var beforeGraph: (() async -> Void)?
  // Runs once Microsoft has a request, before its answer.
  var duringGraph: (() async -> Void)?
  var beforeRefresh: (() async -> Void)?
  // Upload session ranges as Microsoft receives them, and its answer to each.
  var uploads: [(url: URL, range: String, body: Data)] = []
  var uploadReply: () throws -> (Int, Data) = { (200, Data()) }
  var beforeUpload: (() -> Void)?

  private func identity() -> MicrosoftMailIdentity {
    MicrosoftMailIdentity(
      credential: Data("microsoft#\(refreshes)".utf8), accessToken: "synthetic-graph-token",
      scopes: scopes)
  }
  func signIn(hint: String?, settings: MailboxSettingsAccess?) async throws -> MicrosoftMailIdentity
  {
    hints.append(hint)
    self.settings.append(settings)
    guard let settings else { return identity() }
    return MicrosoftMailIdentity(
      credential: Data("microsoft-\(settings.rawValue)".utf8), accessToken: "synthetic-graph-token",
      scopes: grantsSettings ? scopes.union([(grantedSettings ?? settings).scope]) : scopes)
  }
  func refresh(_ credential: Data) async throws -> MicrosoftMailIdentity {
    refreshed.append(credential)
    if let refreshFailure { throw refreshFailure }
    refreshes += 1
    let pause = beforeRefresh
    beforeRefresh = nil
    await pause?()
    return identity()
  }
  func verify(_ identity: MicrosoftMailIdentity) async throws -> GmailRegistrationReceipt {
    guard mailboxAvailable else { throw RegistrationError.gmailUnavailable }
    return GmailRegistrationReceipt(subject: subject, address: address, provider: .microsoftGraph)
  }
  func graph(
    _ identity: MicrosoftMailIdentity, url: URL, method: String, body: Data?, contentType: String
  ) async throws -> (Int, Data) {
    let pause = beforeGraph
    beforeGraph = nil
    await pause?()
    // The real transport checks this as it starts the request.
    if GmailTransport.submissionAllowed?() == false { throw RegistrationError.unavailable }
    await duringGraph?()
    if let graphReply { return try graphReply(method, url, body) }
    guard let body else {
      graphRequests.append(url)
      return (200, Data(#"{"value":[]}"#.utf8))
    }
    if contentType == "text/plain" {
      graphSends.append((url.absoluteString, body))
      return try sendReply()
    }
    graphWrites.append(
      (
        method, url.absoluteString,
        body.isEmpty ? [:] : try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:]
      ))
    return (200, Data(#"{"id":"AAMk-id=","parentFolderId":"AQMk-archive=","isRead":true}"#.utf8))
  }
  func upload(url: URL, body: Data, range: String) async throws -> (Int, Data) {
    beforeUpload?()
    // The real transport checks this as it starts the request.
    if GmailTransport.submissionAllowed?() == false { throw RegistrationError.unavailable }
    uploads.append((url, range, body))
    return try uploadReply()
  }
  // The import grant of every credential but the extended one, and whether Microsoft extends a
  // grant without a prompt, as after an administrator's consent.
  var importGrant: ImportGrant = .never
  var extendsImport = false
  var importExtensions: [Data] = []
  func importGrant(_ credential: Data) -> ImportGrant {
    credential == Data("microsoft-import".utf8) ? .granted : importGrant
  }
  func extendImport(_ credential: Data) async throws -> MicrosoftMailIdentity {
    importExtensions.append(credential)
    guard extendsImport else { throw RegistrationError.gmailUnavailable }
    return MicrosoftMailIdentity(
      credential: Data("microsoft-import".utf8), accessToken: "synthetic-graph-token",
      scopes: scopes.union([GraphMailProvider.importScope]))
  }
}

extension PrivateInboxTests {
  // A Microsoft mailbox is its own connection beside Gmail, even for an account identifier Gmail
  // also uses: its own connection ID, credential and Product Sync descriptor record. Graph reads
  // reach only the person's own mail, Gmail never receives its credential, a refused grant asks
  // for Microsoft again, and removal leaves only its own descriptor to mark removed.
  @Test @MainActor func microsoftMailConnectsBesideGmailAndReadsOnlyItsOwnMail() async throws {
    let keys = DeviceKeychain(service: "dev.unwired.product-sync.tests.\(UUID().uuidString)")
    let account = "account-synthetic-product-subject"
    defer {
      try? keys.remove("registration")
      try? keys.remove("product-sync." + account)
      try? keys.remove("product-sync-enrollment." + account)
      try? keys.remove("product-sync-device-key." + account)
    }
    let google = SyntheticGoogleRegistrationProvider()
    google.scopes = [RegistrationStore.gmailScope]
    let microsoft = SyntheticMicrosoftMailProvider()
    microsoft.subject = "synthetic-product-subject"
    let backend = SyntheticProductSyncBackend()
    var proofUnavailable = false
    var revoked = false
    let store = RegistrationStore(
      keys: keys, deployment: "https://synthetic.example.invalid", clientID: "synthetic-client",
      provider: google, microsoft: microsoft, productSync: backend.backend,
      deviceRevoked: { _ in
        if proofUnavailable { throw RegistrationError.unavailable }
        return revoked
      },
      transport: { request in
        // Only a device registered with the relay renews its Gmail watch.
        guard request.path == "pushRelay:registerDevice" else {
          return try backend.transport(request)
        }
        return (200, Data(#"{"status":"success","value":{}}"#.utf8))
      },
      connect: { identity, device, _ in
        try backend.connect("account-" + identity.subject, device: device)
      })
    _ = try await store.signIn()
    _ = try await store.authorizeGmail()
    let googlePrompts = google.hints

    // The vault operations in the order TypeScript's flow adds a Microsoft mailbox.
    let granted = try await store.signInMailbox(nil, suggest: true, provider: .microsoftGraph)
    #expect(granted["scopes"] as? [String] == ["Mail.Read", "User.Read", "offline_access"])
    // A Google Product Sign-In is never a Microsoft account hint.
    #expect(microsoft.hints == [nil])
    let verified = try await store.verifyMailbox()
    let id = try #require(verified["connection"] as? String)
    #expect(id != MailboxConnection.id(subject: "synthetic-product-subject"))
    #expect(verified["address"] as? String == "casey@example.invalid")
    try await store.retryMailboxCleanup()
    try store.storeMailbox()
    try await store.synchronizeRegistration()
    let listed = try #require(try store.registration()?["mailboxes"] as? [[String: Any]])
    #expect(listed.map { $0["provider"] as? String } == ["gmail", "microsoft-graph"])
    #expect(
      listed.map { $0["address"] as? String } == ["same@example.invalid", "casey@example.invalid"])

    // TypeScript publishes each descriptor under the record native names, by provider account.
    let ring = try #require(try store.loadVault(account)).ring
    let gmailRecord = try ring.identifier("mailbox", "gmail:synthetic-product-subject")
    let microsoftRecord = try ring.identifier(
      "mailbox", "microsoft-graph:synthetic-product-subject")
    func synced(_ key: String) throws -> [[String: Any]] {
      let state = try store.productSyncState(try #require(try store.load()))
      return try #require((state?["vault"] as? [String: Any])?[key] as? [[String: Any]])
    }
    #expect(
      try synced("mailboxes").map { $0["record"] as? String } == [gmailRecord, microsoftRecord])

    let generation = store.mailboxGeneration(id).uuidString
    let inbox = "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages?$top=200"
    let reply = try await store.graph(
      url: inbox, connection: id, address: "casey@example.invalid", generation: generation)
    #expect(reply["status"] as? Int == 200)
    #expect(microsoft.graphRequests.map(\.absoluteString) == [inbox])
    // The renewed tokens stay with the connection.
    #expect(try store.load()?.connection(id)?.credential == Data("microsoft#1".utf8))
    for refused in [
      "https://graph.microsoft.com/v1.0/me/sendMail",
      "https://graph.microsoft.com/v1.0/users/other@example.invalid/messages",
      "https://graph.microsoft.com/v1.0/me/messages/a%2F..%2Fsend",
      "https://graph.microsoft.com.example.invalid/v1.0/me/messages/a",
      "http://graph.microsoft.com/v1.0/me/messages/a",
    ] {
      await #expect(throws: RegistrationError.unavailable) {
        _ = try await store.graph(
          url: refused, connection: id, address: "casey@example.invalid", generation: generation)
      }
    }
    #expect(microsoft.graphRequests.count == 1)

    // Cache preflight permits offline reads, but neither Graph mutation may use an old proof.
    proofUnavailable = true
    try await store.prepareMailbox(id)
    let beforeProofFailure = microsoft.refreshes
    for (read, folder) in [(true, nil), (nil, "archive")] as [(Bool?, String?)] {
      await #expect(throws: RegistrationError.unavailable) {
        _ = try await store.graphModify(
          message: "AAMk-id=", read: read, folder: folder, connection: id,
          address: "casey@example.invalid", generation: generation)
      }
    }
    let mime = "From: casey@example.invalid\r\nTo: sam@example.invalid\r\n\r\nHello\r\n"
    await #expect(throws: RegistrationError.unavailable) {
      _ = try await store.graphSend(
        segments: [["text": mime]], connection: id, address: "casey@example.invalid",
        generation: generation)
    }
    #expect(microsoft.refreshes == beforeProofFailure)
    #expect(microsoft.graphWrites.isEmpty && microsoft.graphSends.isEmpty)
    proofUnavailable = false

    // Sending writes the whole message, base64 encoded, to sendMail; Graph accepts it with 202.
    let sent = try await store.graphSend(
      segments: [["text": mime]], connection: id, address: "casey@example.invalid",
      generation: generation)
    #expect(sent["status"] as? Int == 202)
    #expect(microsoft.graphSends.map(\.url) == ["https://graph.microsoft.com/v1.0/me/sendMail"])
    #expect(microsoft.graphSends.first.flatMap { Data(base64Encoded: $0.body) } == Data(mime.utf8))
    // Malformed segments and a message over Graph's request limit never reach Microsoft.
    for segments in [[["text": "Žluťoučký kůň"]], [["asset": ["id": "../x", "digest": "00"]]]] {
      await #expect(throws: RegistrationError.unavailable) {
        _ = try await store.graphSend(
          segments: segments, connection: id, address: "casey@example.invalid",
          generation: generation)
      }
    }
    await #expect(throws: PrivateInboxError.tooLarge) {
      _ = try await store.graphSend(
        segments: [
          ["text": String(repeating: "a", count: RegistrationStore.graphMessageLimit + 1)]
        ],
        connection: id, address: "casey@example.invalid", generation: generation)
    }
    #expect(microsoft.graphSends.count == 1)
    // A request that never left this device may be sent again; one interrupted later may already
    // be sent, so its outcome is unknown.
    microsoft.sendReply = { throw RegistrationError.unavailable }
    await #expect(throws: RegistrationError.unavailable) {
      _ = try await store.graphSend(
        segments: [["text": mime]], connection: id, address: "casey@example.invalid",
        generation: generation)
    }
    microsoft.sendReply = { throw GmailRequestInterrupted() }
    await #expect(throws: PrivateInboxError.deliveryUnknown) {
      _ = try await store.graphSend(
        segments: [["text": mime]], connection: id, address: "casey@example.invalid",
        generation: generation)
    }
    microsoft.sendReply = { (202, Data()) }

    // Organizing writes one message's read state, its categories or its move, in a request native
    // code builds.
    _ = try await store.graphModify(
      message: "AAMk-id=", read: true, folder: nil, connection: id,
      address: "casey@example.invalid", generation: generation)
    _ = try await store.graphModify(
      message: "AAMk-id=", read: nil, folder: "archive", connection: id,
      address: "casey@example.invalid", generation: generation)
    _ = try await store.graphModify(
      message: "AAMk-id=", read: nil, folder: nil, categories: ["Travel", "Růžová", "👩‍💻 Work"],
      connection: id, address: "casey@example.invalid", generation: generation)
    #expect(
      microsoft.graphWrites.map { "\($0.method) \($0.url)" } == [
        "PATCH https://graph.microsoft.com/v1.0/me/messages/AAMk-id=",
        "POST https://graph.microsoft.com/v1.0/me/messages/AAMk-id=/move",
        "PATCH https://graph.microsoft.com/v1.0/me/messages/AAMk-id=",
      ])
    #expect(
      microsoft.graphWrites.map { $0.body as NSDictionary } == [
        ["isRead": true], ["destinationId": "archive"],
        ["categories": ["Travel", "Růžová", "👩‍💻 Work"]],
      ])
    // A category change is the only change, and each name is one line of at most 255 characters.
    for (read, categories) in [
      (true, ["Travel"]), (nil, [""]), (nil, ["Travel\nBcc"]), (nil, ["Travel\u{2028}Bcc"]),
      (nil, [String(repeating: "a", count: 256)]),
    ] as [(Bool?, [String])] {
      await #expect(throws: RegistrationError.unavailable) {
        _ = try await store.graphModify(
          message: "AAMk-id=", read: read, folder: nil, categories: categories, connection: id,
          address: "casey@example.invalid", generation: generation)
      }
    }
    for (message, read, folder) in [
      ("a/../send", true, nil), ("AAMk-id=", nil, nil), ("AAMk-id=", true, "archive"),
      ("AAMk-id=", nil, "../sendMail"),
    ] as [(String, Bool?, String?)] {
      await #expect(throws: RegistrationError.unavailable) {
        _ = try await store.graphModify(
          message: message, read: read, folder: folder, connection: id,
          address: "casey@example.invalid", generation: generation)
      }
    }
    #expect(microsoft.graphWrites.count == 3)
    // Saving the automatic replies writes only them, wrapped in one mailboxSettings PATCH; another
    // setting, a value of another shape or a body over 1 MiB never reaches Microsoft (#3124).
    for automaticReplies: [String: Any] in [
      ["timeZone": "UTC"], ["status": "disabled", "language": ["locale": "en-US"]],
      ["scheduledStartDateTime": Date()], ["internalReplyMessage": ["language": "en-US"]],
      ["scheduledEndDateTime": ["dateTime": "2026-12-07T07:00:00", "workingHours": "UTC"]],
      ["scheduledEndDateTime": ["dateTime": 1, "timeZone": "UTC"]],
      ["scheduledStartDateTime": ["dateTime": "2026-12-07T07:00:00"]],
      ["scheduledEndDateTime": [:]],
      ["internalReplyMessage": String(repeating: "x", count: 1024 * 1024)],
    ] {
      await #expect(throws: RegistrationError.unavailable) {
        _ = try await store.graphSaveAutomaticReplies(
          automaticReplies: automaticReplies, connection: id, address: "casey@example.invalid",
          generation: generation)
      }
    }
    #expect(microsoft.graphWrites.count == 3)
    let automaticReplies: NSDictionary = [
      "status": "scheduled", "externalReplyMessage": "Back on Monday.",
      "scheduledEndDateTime": ["dateTime": "2026-12-07T07:00:00", "timeZone": "UTC"],
    ]
    let saved = try await store.graphSaveAutomaticReplies(
      automaticReplies: automaticReplies as? [String: Any] ?? [:], connection: id,
      address: "casey@example.invalid", generation: generation)
    #expect(saved["status"] as? Int == 200)
    #expect(
      microsoft.graphWrites.last.map { "\($0.method) \($0.url)" }
        == "PATCH https://graph.microsoft.com/v1.0/me/mailboxSettings")
    #expect(
      microsoft.graphWrites.last?.body as NSDictionary?
        == ["automaticRepliesSetting": automaticReplies])
    // Graph's refusal comes back as Graph sent it, so TypeScript can tell a missing grant apart.
    let refusal = #"{"error":{"code":"ErrorAccessDenied"}}"#
    microsoft.graphReply = { _, _, _ in (403, Data(refusal.utf8)) }
    let refused = try await store.graphSaveAutomaticReplies(
      automaticReplies: ["status": "disabled"], connection: id, address: "casey@example.invalid",
      generation: generation)
    #expect(refused["status"] as? Int == 403)
    #expect(refused["body"] as? String == refusal)
    microsoft.graphReply = nil
    // A category list change creates, recolours or deletes one category, in a request native code
    // builds; any other shape, name, colour or ID never reaches Microsoft (#3292).
    let categories = "https://graph.microsoft.com/v1.0/me/outlook/masterCategories"
    for change: [String: Any] in [
      [:], ["displayName": "Travel"], ["displayName": "Travel", "color": "preset25"],
      ["displayName": "Travel", "color": "Preset1"], ["displayName": "", "color": "none"],
      ["displayName": "Travel\nBcc", "color": "none"],
      ["displayName": String(repeating: "a", count: 256), "color": "none"],
      ["displayName": "Travel", "color": "none", "category": "id"],
      ["displayName": "Travel", "category": "id"], ["category": "a/../b"],
      ["category": "id", "color": 1], ["category": 1], ["category": "id", "displayName": "Travel"],
      ["category": "id", "color": "preset0", "id": "other"],
    ] {
      await #expect(throws: RegistrationError.unavailable) {
        _ = try await store.graphChangeCategory(
          change: change, connection: id, address: "casey@example.invalid",
          generation: generation)
      }
    }
    #expect(microsoft.graphWrites.count == 4)
    for change: [String: Any] in [
      ["displayName": "👩‍💻 Work", "color": "preset24"],
      ["category": "bac262b7-485d-4739-b436-e31467d64fac", "color": "none"],
      ["category": "bac262b7-485d-4739-b436-e31467d64fac"],
    ] {
      _ = try await store.graphChangeCategory(
        change: change, connection: id, address: "casey@example.invalid", generation: generation)
    }
    #expect(
      microsoft.graphWrites.suffix(3).map { "\($0.method) \($0.url)" } == [
        "POST \(categories)",
        "PATCH \(categories)/bac262b7-485d-4739-b436-e31467d64fac",
        "DELETE \(categories)/bac262b7-485d-4739-b436-e31467d64fac",
      ])
    #expect(
      microsoft.graphWrites.suffix(3).map { $0.body as NSDictionary } == [
        ["displayName": "👩‍💻 Work", "color": "preset24"], ["color": "none"], [:],
      ])
    google.gmailRequests = []
    await #expect(throws: RegistrationError.unavailable) {
      _ = try await store.gmail(
        path: "profile", query: [], connection: id, address: "casey@example.invalid",
        generation: generation)
    }
    #expect(google.gmailRequests.isEmpty)

    microsoft.refreshFailure = RegistrationError.gmailUnavailable
    await #expect(throws: RegistrationError.gmailUnavailable) {
      _ = try await store.graph(
        url: inbox, connection: id, address: "casey@example.invalid", generation: generation)
    }
    // Reauthorization stays with Microsoft and suggests the connection's own account.
    microsoft.refreshFailure = nil
    _ = try await store.signInMailbox(id, suggest: true)
    #expect(microsoft.hints.last == "casey@example.invalid")
    _ = try await store.verifyMailbox()
    try store.confirmMailbox(id)
    // A settings feature asks the connection's own account for its grant and saves it in place
    // only when granted for that account; no other sign-in asks for one (#3594).
    #expect(microsoft.settings.allSatisfy { $0 == nil })
    microsoft.grantsSettings = false
    await #expect(throws: RegistrationError.declined) {
      try await store.authorizeMailboxSettings(id, access: .read)
    }
    microsoft.grantsSettings = true
    // A grant that no longer reads mail never replaces a working one.
    let mailScopes = microsoft.scopes
    microsoft.scopes = ["User.Read", "offline_access", "Mail.ReadBasic"]
    await #expect(throws: RegistrationError.declined) {
      try await store.authorizeMailboxSettings(id, access: .read)
    }
    microsoft.scopes = mailScopes
    let microsoftAccount = microsoft.subject
    microsoft.subject = "synthetic-microsoft-other"
    await #expect(throws: RegistrationError.unavailable) {
      try await store.authorizeMailboxSettings(id, access: .read)
    }
    microsoft.subject = microsoftAccount
    _ = try await store.graph(
      url: categories, connection: id, address: "casey@example.invalid", generation: generation)
    #expect(microsoft.refreshed.last != Data("microsoft-read".utf8))
    // A changed primary address reaches the Inbox through its own verification, not this grant.
    microsoft.address = "casey.renamed@example.invalid"
    try await store.authorizeMailboxSettings(id, access: .read)
    microsoft.address = "casey@example.invalid"
    #expect(microsoft.hints.last == "casey@example.invalid")
    #expect(microsoft.settings.suffix(4) == [.read, .read, .read, .read])
    // The open Inbox's next settings read renews the new grant, with no new generation.
    _ = try await store.graph(
      url: categories, connection: id, address: "casey@example.invalid", generation: generation)
    #expect(microsoft.refreshed.last == Data("microsoft-read".utf8))
    let asked = microsoft.settings.count
    // A removed connection asks nothing, and a Gmail one never asks Microsoft.
    await #expect(throws: RegistrationError.unavailable) {
      try await store.authorizeMailboxSettings("missing", access: .write)
    }
    try await store.authorizeMailboxSettings(
      MailboxConnection.id(subject: "synthetic-product-subject"), access: .read)
    #expect(microsoft.settings.count == asked)
    // Editing needs the ReadWrite grant: a Read grant keeps the saved one, and ReadWrite also reads.
    microsoft.grantedSettings = .read
    await #expect(throws: RegistrationError.declined) {
      try await store.authorizeMailboxSettings(id, access: .write)
    }
    _ = try await store.graph(
      url: categories, connection: id, address: "casey@example.invalid", generation: generation)
    #expect(microsoft.refreshed.last != Data("microsoft-write".utf8))
    microsoft.grantedSettings = .write
    try await store.authorizeMailboxSettings(id, access: .write)
    _ = try await store.graph(
      url: categories, connection: id, address: "casey@example.invalid", generation: generation)
    #expect(microsoft.refreshed.last == Data("microsoft-write".utf8))
    try await store.authorizeMailboxSettings(id, access: .read)
    microsoft.grantedSettings = nil
    // Microsoft authorization never prompts Google.
    #expect(google.hints == googlePrompts)

    // Only Gmail watches deliver wakes: routing never hands the Microsoft credential to Google,
    // and the host keeps polling while Microsoft mail has no route.
    let refreshes = google.refreshes
    try await store.routeMailboxes(
      device: PushDevice(token: "0a1b2c", environment: "sandbox"),
      topic: "projects/synthetic-project/topics/gmail-push", now: 0)
    #expect(google.refreshes == refreshes + 1)
    #expect(try store.mailboxRoutes(now: 0)["complete"] as? Bool == false)

    _ = try await store.flowRemoveMailbox(id)
    let removals = try synced("removals")
    #expect(removals.map { $0["record"] as? String } == [microsoftRecord])
    #expect(removals.map { $0["provider"] as? String } == ["microsoft-graph"])
    #expect(removals.map { $0["id"] as? String } == [id])
    #expect(try store.load()?.connections.map(\.receipt.mailProvider) == [.gmail])

    // Reconnecting explicitly restores access; revocation before a write purges that access.
    _ = try await store.signInMailbox(nil, suggest: false, provider: .microsoftGraph)
    _ = try await store.verifyMailbox()
    try await store.retryMailboxCleanup()
    try store.storeMailbox()
    try await store.synchronizeRegistration()
    let renewed = store.mailboxGeneration(id).uuidString
    let beforeRevocation = microsoft.refreshes
    revoked = true
    await #expect(throws: RegistrationError.revoked) {
      _ = try await store.graphModify(
        message: "AAMk-id=", read: nil, folder: "archive", connection: id,
        address: "casey@example.invalid", generation: renewed)
    }
    #expect(microsoft.refreshes == beforeRevocation)
    #expect(microsoft.graphWrites.count == 7)
    #expect(try keys.read("registration") == nil)
    #expect(try keys.read("product-sync." + account) == nil)
  }

  // The authorization callback names the outcome: a code for this request, a declined consent,
  // or a tenant or account Microsoft does not admit. PKCE follows RFC 7636.
  @Test @MainActor func microsoftAuthorizationCallbacksMapToSetupOutcomes() async throws {
    func code(_ query: String) throws -> String {
      try GraphMailProvider.authorizationCode(
        #require(URL(string: "msauth.dev.unwired.mail://auth?" + query)), state: "expected",
        callbackScheme: "msauth.dev.unwired.mail")
    }
    #expect(try code("code=granted&state=expected") == "granted")
    #expect(throws: RegistrationError.declined) { try code("error=access_denied&state=expected") }
    #expect(throws: RegistrationError.gmailUnavailable) {
      try code("error=consent_required&state=expected")
    }
    #expect(throws: RegistrationError.unavailable) { try code("code=granted&state=other") }
    #expect(throws: RegistrationError.unavailable) { try code("error=access_denied&state=other") }
    #expect(throws: RegistrationError.unavailable) { try code("error=access_denied") }
    #expect(throws: RegistrationError.unavailable) {
      try code("code=granted&state=expected&state=other")
    }
    // Outlook.com answers with the redirect URI's trailing slash.
    #expect(
      try GraphMailProvider.authorizationCode(
        #require(URL(string: "msauth.dev.unwired.mail://auth/?code=granted&state=expected")),
        state: "expected", callbackScheme: "msauth.dev.unwired.mail") == "granted")
    for other in ["other", "auth/other", "auth//"] {
      #expect(throws: RegistrationError.unavailable) {
        try GraphMailProvider.authorizationCode(
          #require(URL(string: "msauth.dev.unwired.mail://\(other)?code=granted&state=expected")),
          state: "expected", callbackScheme: "msauth.dev.unwired.mail")
      }
    }
    #expect(
      GraphMailProvider.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ControlledMicrosoftHTTP.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let provider = GraphMailProvider(
      clientID: "synthetic-client", callbackScheme: "msauth.dev.unwired.mail",
      authenticate: { url, _ in
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.first { $0.name == "scope" }?.value == GraphMailProvider.scopes)
        #expect(query.first { $0.name == "code_challenge_method" }?.value == "S256")
        let state = try #require(query.first { $0.name == "state" }?.value)
        return try #require(
          URL(string: "msauth.dev.unwired.mail://auth?code=synthetic-code&state=" + state))
      }, session: session)
    let identity = try await provider.signIn(hint: nil, settings: nil)
    #expect(identity.scopes == ["User.Read", "Mail.Read"])
    let mailbox = try await provider.verify(identity)
    #expect(mailbox.subject == "synthetic-microsoft" && mailbox.mailProvider == .microsoftGraph)
    #expect(mailbox.address == "casey@example.invalid")
    let expired = MicrosoftTokens(
      accessToken: "synthetic-expired", refreshToken: "synthetic-old-refresh",
      expiresAt: .distantPast, scopes: ["Mail.Read"])
    // A connection granted only reading, or reading and organizing, keeps its grant on refresh;
    // organizing and sending ask again.
    #expect(
      GraphMailProvider.refreshScopes(["Mail.Read", "User.Read"])
        == "offline_access User.Read Mail.Read")
    #expect(
      GraphMailProvider.refreshScopes(["https://graph.microsoft.com/Mail.ReadWrite"])
        == "offline_access User.Read Mail.ReadWrite")
    #expect(
      GraphMailProvider.refreshScopes([
        "https://graph.microsoft.com/Mail.ReadWrite", "https://graph.microsoft.com/Mail.Send",
      ]) == GraphMailProvider.scopes)
    // A granted mailbox settings scope stays on refresh; none is asked for without one (#3050).
    #expect(
      GraphMailProvider.refreshScopes([
        "https://graph.microsoft.com/Mail.ReadWrite", "https://graph.microsoft.com/Mail.Send",
        "https://graph.microsoft.com/MailboxSettings.Read",
      ]) == GraphMailProvider.scopes + " MailboxSettings.Read")
    #expect(
      GraphMailProvider.refreshScopes([
        "Mail.Read", "MailboxSettings.ReadWrite", "MailboxSettings.Read",
      ])
        == "offline_access User.Read Mail.Read MailboxSettings.ReadWrite")
    let refreshed = try await provider.refresh(JSONEncoder().encode(expired))
    #expect(
      try JSONDecoder().decode(MicrosoftTokens.self, from: refreshed.credential).refreshToken
        == "synthetic-refresh")
    let requests = ControlledMicrosoftHTTP.probe.requests()
    let tokenRequests = requests.filter { $0.url?.path.hasSuffix("/token") == true }
    #expect(tokenRequests.count == 2)
    #expect(tokenRequests.allSatisfy { $0.httpMethod == "POST" })
    #expect(
      tokenRequests.allSatisfy {
        $0.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded"
      })
    #expect(tokenRequests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
    // A write is sent with its own method, JSON body and immutable IDs.
    let written = try await provider.graph(
      identity, url: #require(URL(string: GraphMailProvider.graph + "/me/messages/AAMk-id=")),
      method: "PATCH", body: Data(#"{"isRead":true}"#.utf8), contentType: "application/json")
    #expect(written.0 == 200)
    let write = try #require(ControlledMicrosoftHTTP.probe.requests().last)
    #expect(write.httpMethod == "PATCH")
    #expect(write.value(forHTTPHeaderField: "Content-Type") == "application/json")
    #expect(write.value(forHTTPHeaderField: "Prefer")?.contains("ImmutableId") == true)
    // A send carries the base64 encoded message as text.
    _ = try await provider.graph(
      identity, url: #require(URL(string: GraphMailProvider.graph + "/me/sendMail")),
      method: "POST", body: Data("RnJvbTo=".utf8), contentType: "text/plain")
    let send = try #require(ControlledMicrosoftHTTP.probe.requests().last)
    #expect(send.httpMethod == "POST")
    #expect(send.value(forHTTPHeaderField: "Content-Type") == "text/plain")
    // An upload session's range goes to its own pre-authorized URL without the Graph token.
    let uploadURL =
      "https://outlook.office.com/api/v2.0/me/Messages('AAMk-id=')/AttachmentSessions('s')?authtoken=t"
    _ = try await provider.upload(
      url: #require(URL(string: uploadURL)), body: Data([1, 2, 3]), range: "bytes 0-2/3")
    let range = try #require(ControlledMicrosoftHTTP.probe.requests().last)
    #expect(range.url?.absoluteString == uploadURL && range.httpMethod == "PUT")
    #expect(range.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(range.value(forHTTPHeaderField: "Content-Range") == "bytes 0-2/3")
    #expect(range.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream")
    // A range whose mailbox lost its access meanwhile never starts.
    let started = ControlledMicrosoftHTTP.probe.requests().count
    await #expect(throws: RegistrationError.unavailable) {
      try await GmailTransport.$submissionAllowed.withValue({ false }) {
        _ = try await provider.upload(
          url: #require(URL(string: uploadURL)), body: Data([1, 2, 3]), range: "bytes 0-2/3")
      }
    }
    #expect(ControlledMicrosoftHTTP.probe.requests().count == started)
    let graph = ControlledMicrosoftHTTP.probe.requests().filter {
      $0.url?.host == "graph.microsoft.com" && $0.httpMethod == "GET"
    }
    #expect(graph.map { $0.url!.path } == ["/v1.0/me", "/v1.0/me/mailFolders/inbox"])
    #expect(
      graph.allSatisfy {
        $0.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-access"
      })
    #expect(
      graph.allSatisfy { $0.value(forHTTPHeaderField: "Prefer")?.contains("ImmutableId") == true })
    await #expect(throws: RegistrationError.gmailUnavailable) {
      _ = try await provider.verify(
        MicrosoftMailIdentity(
          credential: Data(), accessToken: "synthetic-denied", scopes: ["Mail.Read"]))
    }
    // Offline verification is transient, so the flow keeps the saved Inbox open instead of asking
    // for Microsoft again.
    do {
      _ = try await provider.verify(
        MicrosoftMailIdentity(
          credential: Data(), accessToken: "synthetic-offline", scopes: ["Mail.Read"]))
      Issue.record("Offline verification succeeded")
    } catch {
      #expect(RegistrationStore.rejectionCode(error) == "offline")
    }
    for path in [
      "/v1.0/me/mailfolders('AQMk-id=')/messages/delta?$skiptoken=opaque",
      "/v1.0/me/mailFolders/AQMk-id=/messages/delta?$deltatoken=opaque",
      "/v1.0/me/mailfolders('AQMk-id=')/messages?$skip=50",
      "/v1.0/me/mailFolders/inbox/messages/AAMk-id=?$select=id",
      "/v1.0/me/messages/AAMk-id=/attachments?$skip=50",
      "/v1.0/me/messages/AAMk-id=/$value",
      "/v1.0/me/mailFolders?$select=id,displayName&$top=100",
      "/v1.0/me/mailFolders/deleteditems?$select=id",
      "/v1.0/me/mailFolders/AQMk-id=/childFolders?$select=id,displayName&$top=100",
      "/v1.0/me/messages/AAMk-id=?$select=id,parentFolderId,isRead",
      "/v1.0/me/messages?$search=%22plan%22&$top=20",
    ] {
      #expect(
        try RegistrationStore.graphURL("https://graph.microsoft.com" + path).host
          == "graph.microsoft.com")
    }
    // A settings feature asks for its mailbox settings grant beside the mail scopes (#3594).
    for (access, scope) in [
      (MailboxSettingsAccess.read, "MailboxSettings.Read"), (.write, "MailboxSettings.ReadWrite"),
    ] {
      let asking = GraphMailProvider(
        clientID: "synthetic-client", callbackScheme: "msauth.dev.unwired.mail",
        authenticate: { url, _ in
          let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
          #expect(
            query.first { $0.name == "scope" }?.value == GraphMailProvider.scopes + " " + scope)
          #expect(query.first { $0.name == "login_hint" }?.value == "casey@example.invalid")
          let state = try #require(query.first { $0.name == "state" }?.value)
          return try #require(
            URL(string: "msauth.dev.unwired.mail://auth?code=synthetic-code&state=" + state))
        }, session: session)
      _ = try await asking.signIn(hint: "casey@example.invalid", settings: access)
    }
  }

  // Of Outlook's mailbox settings, reads reach only the automatic replies (#3050).
  @Test @MainActor func graphReadsReachOnlyTheAutomaticRepliesSetting() throws {
    #expect(
      try RegistrationStore.graphURL(
        "https://graph.microsoft.com/v1.0/me/mailboxSettings/automaticRepliesSetting"
      ).host == "graph.microsoft.com")
    for path in [
      "/v1.0/me/mailboxSettings", "/v1.0/me/mailboxSettings/timeZone",
      "/v1.0/me/mailboxSettings/automaticRepliesSetting/x",
      "/v1.0/me/mailboxSettings/automaticRepliesSetting%2Fx", "/v1.0/me/mailboxSettings/language",
      "/v1.0/users/me/mailboxSettings/automaticRepliesSetting",
    ] {
      #expect(throws: RegistrationError.unavailable) {
        _ = try RegistrationStore.graphURL("https://graph.microsoft.com" + path)
      }
    }
  }

  // Of Outlook's own resources, reads reach only the category list (#3091).
  @Test @MainActor func graphReadsReachOnlyTheOutlookCategoryList() throws {
    #expect(
      try RegistrationStore.graphURL("https://graph.microsoft.com/v1.0/me/outlook/masterCategories")
        .host == "graph.microsoft.com")
    for path in [
      "/v1.0/me/outlook", "/v1.0/me/outlook/masterCategories/x",
      "/v1.0/me/outlook/masterCategories%2Fx", "/v1.0/me/outlook/supportedLanguages",
      "/v1.0/users/me/outlook/masterCategories",
    ] {
      #expect(throws: RegistrationError.unavailable) {
        _ = try RegistrationStore.graphURL("https://graph.microsoft.com" + path)
      }
    }
  }

  // A message too large for one sendMail request becomes an Outlook draft before its handoff: the
  // drafts an interrupted attempt left under its Message-ID are deleted, its MIME without files is
  // saved, a small file is attached in one request and a large one through an upload session,
  // which never receives the Graph token. A refusal deletes the new draft; only sending the draft
  // can be unknown.
  @Test @MainActor func largeMicrosoftMessagesBecomeDraftsWithVerifiedFiles() async throws {
    let service = "dev.unwired.microsoft-drafts.tests.\(UUID().uuidString)"
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let keys = DeviceKeychain(service: service)
    let account = "account-synthetic-subject"
    defer {
      try? keys.remove("registration")
      try? keys.remove("product-sync." + account)
      try? DeviceKeychain(service: service + ".database").remove("encryption-key")
      try? FileManager.default.removeItem(at: directory)
    }
    let google = SyntheticGoogleRegistrationProvider()
    let microsoft = SyntheticMicrosoftMailProvider()
    microsoft.scopes = ["Mail.ReadWrite", "Mail.Send", "User.Read", "offline_access"]
    let backend = SyntheticProductSyncBackend()
    var proofUnavailable = false
    var revoked = false
    let store = RegistrationStore(
      keys: keys, deployment: "https://synthetic.example.invalid", clientID: "synthetic-client",
      provider: google, microsoft: microsoft, productSync: backend.backend,
      deviceRevoked: { _ in
        if proofUnavailable { throw RegistrationError.unavailable }
        return revoked
      }, transport: { try backend.transport($0) },
      mailCache: PrivateInboxStore(directory: directory, service: service),
      connect: { identity, device, _ in
        try backend.connect("account-" + identity.subject, device: device)
      })
    _ = try await store.signIn()
    let owner = try #require(try store.load()?.product?.productAccountId)
    _ = try await store.signInMailbox(nil, suggest: true, provider: .microsoftGraph)
    let id = try #require(try await store.verifyMailbox()["connection"] as? String)
    try await store.retryMailboxCleanup()
    try store.storeMailbox()
    var generation = store.mailboxGeneration(id).uuidString
    let address = microsoft.address

    func imported(_ asset: String, _ bytes: Data) async throws -> [String: Any] {
      let stored = try await store.importDraftAsset(
        owner: owner, id: asset,
        source: ["kind": "data", "uri": "data:image/png;base64," + bytes.base64EncodedString()])
      return ["id": asset, "digest": try #require(stored["digest"] as? String)]
    }
    let small = Data((0..<200).map { UInt8(truncatingIfNeeded: $0 &* 7) })
    let large = Data(
      (0..<(RegistrationStore.graphUploadRange + 10)).map {
        UInt8(truncatingIfNeeded: $0 &* 13)
      })
    let files: [Any] = [
      [
        "asset": try await imported("assetsmall1", small), "name": "chart.png", "type": "image/png",
        "contentId": "assetsmall1@unwired.invalid",
      ],
      [
        "asset": try await imported("assetlarge1", large), "name": "plan.pdf",
        "type": "application/pdf",
      ],
    ]
    let mime = "From: casey@example.invalid\r\nMessage-ID: <m1.b1@example.invalid>\r\n\r\nHello\r\n"
    let messages = "https://graph.microsoft.com/v1.0/me/messages"
    var writes: [(request: String, body: Data?)] = []
    var leftover = true
    microsoft.graphReply = { method, url, body in
      writes.append(("\(method) \(url.absoluteString)", body))
      switch (method, url.path) {
      case ("GET", "/v1.0/me/mailFolders/drafts/messages"):
        return (200, Data((leftover ? #"{"value":[{"id":"AAMk-left="}]}"# : #"{"value":[]}"#).utf8))
      case ("DELETE", _):
        leftover = false
        return (204, Data())
      case ("POST", "/v1.0/me/messages"): return (201, Data(#"{"id":"AAMk-draft="}"#.utf8))
      case ("POST", "/v1.0/me/messages/AAMk-draft=/attachments"):
        return (body.map { $0.count <= 4 * 1024 * 1024 } == true ? 201 : 413, Data("{}".utf8))
      case ("POST", "/v1.0/me/messages/AAMk-draft=/attachments/createUploadSession"):
        return (
          201,
          Data(
            #"{"uploadUrl":"https://outlook.office.com/api/v2.0/Messages('AAMk-draft=')/AttachmentSessions('s1')?authtoken=t"}"#
              .utf8)
        )
      case ("POST", "/v1.0/me/messages/AAMk-draft=/send"): return try microsoft.sendReply()
      default: return (400, Data())
      }
    }
    func prepare(_ files: [Any]) async throws -> [String: Any] {
      try await store.graphPrepare(
        segments: [["text": mime]], messageId: "m1.b1@example.invalid", files: files,
        connection: id, address: address, generation: generation)
    }
    func rangeReply() throws -> (Int, Data) {
      let range = try #require(microsoft.uploads.last?.range)
      let final = "bytes \(RegistrationStore.graphUploadRange)-\(large.count - 1)/\(large.count)"
      return (range == final ? 201 : 200, Data())
    }
    microsoft.uploadReply = rangeReply

    let kept = try await prepare(files)
    #expect(kept["status"] as? Int == 201 && kept["body"] as? String == #"{"id":"AAMk-draft="}"#)
    #expect(
      writes.map(\.request) == [
        "GET https://graph.microsoft.com/v1.0/me/mailFolders/drafts/messages?$filter=internetMessageId%20eq%20'%3Cm1.b1@example.invalid%3E'&$select=id",
        "DELETE \(messages)/AAMk-left=",
        "GET https://graph.microsoft.com/v1.0/me/mailFolders/drafts/messages?$filter=internetMessageId%20eq%20'%3Cm1.b1@example.invalid%3E'&$select=id",
        "POST \(messages)",
        "POST \(messages)/AAMk-draft=/attachments",
        "POST \(messages)/AAMk-draft=/attachments/createUploadSession",
      ])
    #expect(writes[3].body.flatMap { Data(base64Encoded: $0) } == Data(mime.utf8))
    func json(_ index: Int) throws -> NSDictionary {
      let body = try #require(writes[index].body)
      return try #require(try JSONSerialization.jsonObject(with: body) as? NSDictionary)
    }
    #expect(
      try json(4) == [
        "@odata.type": "#microsoft.graph.fileAttachment", "name": "chart.png",
        "contentType": "image/png", "isInline": true, "contentId": "assetsmall1@unwired.invalid",
        "contentBytes": small.base64EncodedString(),
      ])
    #expect(
      try json(5) == [
        "AttachmentItem": [
          "attachmentType": "file", "name": "plan.pdf", "contentType": "application/pdf",
          "isInline": false, "size": large.count,
        ]
      ])
    #expect(
      microsoft.uploads.map(\.range) == [
        "bytes 0-\(RegistrationStore.graphUploadRange - 1)/\(large.count)",
        "bytes \(RegistrationStore.graphUploadRange)-\(large.count - 1)/\(large.count)",
      ])
    #expect(microsoft.uploads.reduce(Data()) { $0 + $1.body } == large)
    #expect(microsoft.uploads.allSatisfy { $0.url.host == "outlook.office.com" })

    // Slash-heavy base64 must still fit the whole JSON request. Files at 3 MB use sessions,
    // leaving room for metadata below that boundary instead of filling 4 MiB with base64 alone.
    for size in [2_500_000, 2_999_999, 3_000_000, 3 * 1024 * 1024 - 1] {
      let bytes = Data(repeating: 0xff, count: size)
      let file: [Any] = [
        [
          "asset": try await imported("assetedge\(size)", bytes),
          "name": String(repeating: "a", count: 240) + ".bin", "type": "application/octet-stream",
        ]
      ]
      writes = []
      let uploaded = microsoft.uploads.count
      microsoft.uploadReply = { (201, Data()) }
      let prepared = try await prepare(file)
      #expect(prepared["status"] as? Int == 201)
      if size < 3_000_000 {
        #expect(writes.last?.request == "POST \(messages)/AAMk-draft=/attachments")
        let body = try #require(writes.last?.body)
        #expect(body.count <= 4 * 1024 * 1024)
        let attachment = try #require(
          try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(
          (attachment["contentBytes"] as? String).flatMap { Data(base64Encoded: $0) } == bytes)
        #expect(microsoft.uploads.count == uploaded)
      } else {
        #expect(
          writes.last?.request == "POST \(messages)/AAMk-draft=/attachments/createUploadSession")
        #expect(microsoft.uploads.count == uploaded + 1)
        #expect(microsoft.uploads.last?.body == bytes)
      }
    }
    microsoft.uploadReply = rangeReply

    // Each range requires fresh device proof, even though its URL carries upload permission.
    let beforeUnavailable = microsoft.uploads.count
    microsoft.uploadReply = {
      proofUnavailable = true
      return (200, Data())
    }
    await #expect(throws: RegistrationError.unavailable) { _ = try await prepare(files) }
    #expect(microsoft.uploads.count == beforeUnavailable + 1)
    proofUnavailable = false
    microsoft.uploadReply = rangeReply

    // Sending the draft is the only request whose outcome may be unknown.
    let sent = try await store.graphSendDraft(
      draft: "AAMk-draft=", connection: id, address: address, generation: generation)
    #expect(
      sent["status"] as? Int == 202 && writes.last?.request == "POST \(messages)/AAMk-draft=/send")
    microsoft.sendReply = { throw GmailRequestInterrupted() }
    await #expect(throws: PrivateInboxError.deliveryUnknown) {
      _ = try await store.graphSendDraft(
        draft: "AAMk-draft=", connection: id, address: address, generation: generation)
    }
    await #expect(throws: RegistrationError.unavailable) {
      _ = try await store.graphSendDraft(
        draft: "../send", connection: id, address: address, generation: generation)
    }

    // Only Graph's final 201 confirms the attachment. An incomplete or unexpected success must
    // not make the draft sendable without its file.
    for status in [200, 201, 202, 204] {
      microsoft.uploadReply = { (status, Data()) }
      writes = []
      await #expect(throws: RegistrationError.unavailable) { _ = try await prepare(files) }
      #expect(writes.last?.request == "DELETE \(messages)/AAMk-draft=")
    }

    // A refused range returns Microsoft's answer and deletes the new draft; an upload URL outside
    // Microsoft, or a file whose bytes no longer verify, reaches nothing and deletes it too.
    leftover = false
    microsoft.uploadReply = { (500, Data("busy".utf8)) }
    writes = []
    let refused = try await prepare(files)
    #expect(refused["status"] as? Int == 500 && refused["body"] as? String == "busy")
    #expect(writes.last?.request == "DELETE \(messages)/AAMk-draft=")
    microsoft.uploadReply = rangeReply
    let reply = try #require(microsoft.graphReply)
    microsoft.graphReply = { method, url, body in
      url.path.hasSuffix("/createUploadSession")
        ? (201, Data(#"{"uploadUrl":"https://uploads.example.invalid/s?authtoken=t"}"#.utf8))
        : try reply(method, url, body)
    }
    let uploaded = microsoft.uploads.count
    writes = []
    await #expect(throws: RegistrationError.unavailable) { _ = try await prepare(files) }
    #expect(microsoft.uploads.count == uploaded)
    #expect(writes.last?.request == "DELETE \(messages)/AAMk-draft=")
    writes = []
    let missing: [Any] = [
      [
        "asset": ["id": "assetsmall1", "digest": String(repeating: "0", count: 64)],
        "name": "chart.png", "type": "image/png",
      ]
    ]
    await #expect(throws: PrivateInboxError.attachmentMissing) { _ = try await prepare(missing) }
    #expect(writes.last?.request == "DELETE \(messages)/AAMk-draft=")
    // Malformed files or Message-IDs are refused before any request.
    writes = []
    for invalid: [Any] in [
      [
        [
          "asset": ["id": "../x", "digest": String(repeating: "0", count: 64)], "name": "a",
          "type": "image/png",
        ]
      ],
      [
        [
          "asset": ["id": "assetsmall1", "digest": String(repeating: "0", count: 64)], "name": "a",
          "type": "image png",
        ]
      ],
    ] {
      await #expect(throws: RegistrationError.unavailable) { _ = try await prepare(invalid) }
    }
    await #expect(throws: RegistrationError.unavailable) {
      _ = try await store.graphPrepare(
        segments: [["text": mime]], messageId: "m1' or 1 eq 1", files: [], connection: id,
        address: address, generation: generation)
    }
    #expect(writes.isEmpty)

    // Cleanup resumes after a lost reply and removes every matching draft, including another
    // page whose offset would change as messages disappear.
    var remaining = ["AAMk-orphan1=", "AAMk-orphan2="]
    microsoft.graphReply = { method, url, body in
      if method == "GET" {
        let found = remaining.first.map { [["id": $0]] } ?? []
        return (200, try JSONSerialization.data(withJSONObject: ["value": found]))
      }
      if method == "DELETE", let draft = remaining.first, url.path.hasSuffix(draft) {
        remaining.removeFirst()
        return (204, Data())
      }
      return try reply(method, url, body)
    }
    let cleaned = try await store.graphDiscard(
      messageId: "m1.b1@example.invalid", connection: id,
      address: address, generation: generation)
    #expect(cleaned["status"] as? Int == 204 && remaining.isEmpty)
    // Preparation uses the same complete cleanup before it creates a replacement draft.
    remaining = ["AAMk-orphan1=", "AAMk-orphan2="]
    let replaced = try await prepare([])
    #expect(replaced["status"] as? Int == 201 && remaining.isEmpty)

    // The mailbox's access ends while the gate is released, before a range starts.
    microsoft.graphReply = reply
    let started = microsoft.uploads.count
    var reached = 0
    microsoft.beforeUpload = {
      reached += 1
      store.forgetMailboxAccess()
    }
    await #expect(throws: (any Error).self) { _ = try await prepare(files) }
    #expect(reached == 1 && microsoft.uploads.count == started)
    microsoft.beforeUpload = nil
    _ = try await store.refreshMailbox(id)
    _ = try await store.verifyMailbox()
    try store.confirmMailbox(id)
    generation = store.mailboxGeneration(id).uuidString

    // A positive revocation between ranges purges local authorization before any later PUT.
    let beforeRevoked = microsoft.uploads.count
    microsoft.uploadReply = {
      revoked = true
      return (200, Data())
    }
    await #expect(throws: RegistrationError.revoked) { _ = try await prepare(files) }
    #expect(microsoft.uploads.count == beforeRevoked + 1)
    #expect(try store.load() == nil)
  }

  // A personal account never asks for Graph's import grant. A work or school account asks once
  // per session without a prompt; a refusal keeps its tokens and mail access, and a grant an
  // administrator consented to is kept. The import sends the MIME base64 encoded to the beta API.
  @Test @MainActor func microsoftImportGrantIsAskedSilentlyOncePerSession() async throws {
    let service = "dev.unwired.microsoft-import.tests.\(UUID().uuidString)"
    let keys = DeviceKeychain(service: service)
    let account = "account-synthetic-subject"
    defer {
      try? keys.remove("registration")
      try? keys.remove("product-sync." + account)
    }
    let microsoft = SyntheticMicrosoftMailProvider()
    microsoft.scopes = ["Mail.ReadWrite", "Mail.Send", "User.Read", "offline_access"]
    let backend = SyntheticProductSyncBackend()
    let store = RegistrationStore(
      keys: keys, deployment: "https://synthetic.example.invalid", clientID: "synthetic-client",
      provider: SyntheticGoogleRegistrationProvider(), microsoft: microsoft,
      productSync: backend.backend, deviceRevoked: { _ in false },
      transport: { try backend.transport($0) },
      connect: { identity, device, _ in
        try backend.connect("account-" + identity.subject, device: device)
      })
    _ = try await store.signIn()
    _ = try await store.signInMailbox(nil, suggest: true, provider: .microsoftGraph)
    let id = try #require(try await store.verifyMailbox()["connection"] as? String)
    try await store.retryMailboxCleanup()
    try store.storeMailbox()
    let address = microsoft.address
    let generation = store.mailboxGeneration(id).uuidString
    func credential() throws -> Data? { try store.load()?.connection(id)?.credential }

    #expect(try await !store.graphImports(connection: id, address: address))
    #expect(microsoft.importExtensions.isEmpty)

    microsoft.importGrant = .askable
    let saved = try credential()
    #expect(try await !store.graphImports(connection: id, address: address))
    #expect(try await !store.graphImports(connection: id, address: address))
    #expect(microsoft.importExtensions == [try #require(saved)])
    #expect(try credential() == saved)
    let inbox = "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages?$top=200"
    let reply = try await store.graph(
      url: inbox, connection: id, address: address, generation: generation)
    #expect(reply["status"] as? Int == 200)
    #expect(microsoft.refreshed.last == saved)

    store.importGrantRequests.removeAll()
    microsoft.extendsImport = true
    #expect(try await store.graphImports(connection: id, address: address))
    #expect(try credential() == Data("microsoft-import".utf8))
    #expect(try await store.graphImports(connection: id, address: address))
    #expect(microsoft.importExtensions.count == 2)

    let mime =
      Data("Message-ID: <trip@example.org>\r\nSubject: Lisbon\r\n\r\nCaf".utf8) + Data([0xE9])
    microsoft.sendReply = { (201, Data(#"{"id":"AAMk-copy=","isDraft":false}"#.utf8)) }
    let imported = try await store.graphImport(
      folder: "inbox", message: mime, connection: id, address: address, generation: generation)
    #expect(imported["status"] as? Int == 201)
    #expect(
      microsoft.graphSends.map(\.url) == [
        "https://graph.microsoft.com/beta/me/mailFolders/inbox/importMime"
      ])
    #expect(microsoft.graphSends.first.flatMap { Data(base64Encoded: $0.body) } == mime)
    for (folder, message) in [
      ("../inbox", mime), ("inbox", Data(count: RegistrationStore.graphMessageLimit + 1)),
    ] {
      await #expect(throws: RegistrationError.unavailable) {
        _ = try await store.graphImport(
          folder: folder, message: message, connection: id, address: address,
          generation: generation)
      }
    }
  }

  // The next change is saved while the provider answers this one (#4505).
  @Test @MainActor func aProviderWriteLeavesTheOperationGateToALocalSave() async throws {
    let keys = DeviceKeychain(
      service: "dev.unwired.provider-write.tests.\(UUID().uuidString)",
      items: .init(RecordingKeychain(), available: false))
    let google = SyntheticGoogleRegistrationProvider()
    google.scopes = [RegistrationStore.gmailScope]
    let microsoft = SyntheticMicrosoftMailProvider()
    microsoft.scopes = ["Mail.ReadWrite", "Mail.Send", "User.Read", "offline_access"]
    let backend = SyntheticProductSyncBackend()
    let store = RegistrationStore(
      keys: keys, deployment: "https://synthetic.example.invalid", clientID: "synthetic-client",
      provider: google, microsoft: microsoft, productSync: backend.backend,
      deviceRevoked: { _ in false }, transport: { try backend.transport($0) },
      connect: { identity, device, _ in
        try backend.connect("account-" + identity.subject, device: device)
      })
    _ = try await store.signIn()
    _ = try await store.authorizeGmail()
    _ = try await store.signInMailbox(nil, suggest: true, provider: .microsoftGraph)
    let id = try #require(try await store.verifyMailbox()["connection"] as? String)
    try await store.retryMailboxCleanup()
    try store.storeMailbox()
    let account = try store.mailboxAccount(id).productAccountId
    let gate = RegistrationOperationGate()
    func gmail() throws -> GmailMailboxAccess {
      try GmailMailboxAccess(
        store: store, gate: gate, account: account,
        connection: MailboxConnection.id(subject: google.subject))
    }
    func outlook() throws -> GmailMailboxAccess {
      try GmailMailboxAccess(
        store: store, gate: gate, account: account, connection: id, provider: .microsoftGraph)
    }
    let mime = Data("Message-ID: <trip@example.org>\r\n\r\nHello\r\n".utf8)
    let writes: [() async throws -> Int] = [
      { try await gmail().request(.modify(message: "1", add: [], remove: ["INBOX"])).status },
      { try await gmail().request(.importMessage(mime, labels: ["INBOX"])).status },
      { try await outlook().graph(.modify("AAMk-id=", folder: "archive")).status },
      { try await outlook().graph(.importMIME(folder: "inbox", message: mime)).status },
    ]
    for (index, write) in writes.enumerated() {
      let answering = MailboxPause()
      google.beforeGmail = { await answering.wait() }
      microsoft.beforeGraph = { await answering.wait() }
      let writing = Task { try await write() }
      await answering.reached()
      let held = !gate.tryAcquire()
      if !held { gate.release() }
      #expect(!held, "Write \(index) keeps the gate")
      answering.resume()
      #expect([200, 202].contains(try await writing.value))
      google.beforeGmail = nil
      microsoft.beforeGraph = nil
    }
    // Private Sync can meanwhile change who owns the connection, while the token renews or just
    // before the request starts. The change then stays here.
    google.gmailReply = { _, _ in
      Issue.record("The write reached Gmail")
      return (200, Data("{}".utf8))
    }
    microsoft.graphReply = { _, _, _ in
      Issue.record("The write reached Microsoft")
      return (200, Data("{}".utf8))
    }
    for (index, write) in (writes + writes).enumerated() {
      let waiting = MailboxPause()
      if index < writes.count {
        google.beforeRefresh = { await waiting.wait() }
        microsoft.beforeRefresh = { await waiting.wait() }
      } else {
        google.beforeGmail = { await waiting.wait() }
        microsoft.beforeGraph = { await waiting.wait() }
      }
      let writing = Task { try await write() }
      await waiting.reached()
      var saved = try #require(try store.load())
      saved.profiles = try JSONSerialization.data(withJSONObject: [
        "profiles": [],
        "owners": [
          [
            "record": "mailbox.moved", "epoch": "\(index)", "version": 1, "profile": "default",
            "updatedAt": 1.0,
          ]
        ],
      ])
      try store.save(saved)
      waiting.resume()
      await #expect(throws: PrivateInboxError.mailboxInvalidated, "Write \(index)") {
        try await writing.value
      }
      google.beforeRefresh = nil
      microsoft.beforeRefresh = nil
      google.beforeGmail = nil
      microsoft.beforeGraph = nil
    }
  }

  // Only a work or school token that writes mail can hold or ask for the import grant: its tenant
  // is an organization's, while a personal account's token is opaque or names the consumer tenant.
  @Test @MainActor func onlyWorkOrSchoolMailWritersCanHoldTheImportGrant() throws {
    let provider = GraphMailProvider(
      clientID: "synthetic-client", callbackScheme: "synthetic"
    ) { _, _ in
      throw RegistrationError.cancelled
    }
    func token(_ tenant: String?) -> String {
      let claims = tenant.map { #"{"tid":"\#($0)"}"# } ?? "{}"
      let payload = Data(claims.utf8).base64EncodedString()
        .replacing("=", with: "").replacing("+", with: "-")
        .replacing("/", with: "_")
      return "e30." + payload + ".signature"
    }
    func grant(_ access: String, _ scopes: [String]) throws -> ImportGrant {
      provider.importGrant(
        try JSONEncoder().encode(
          MicrosoftTokens(
            accessToken: access, refreshToken: "refresh", expiresAt: Date(), scopes: scopes)))
    }
    let mail = ["offline_access", "User.Read", "Mail.ReadWrite"]
    let organization = token("5f0c2c64-2b5c-4f4e-8a5e-7b6d3c2a1f00")
    #expect(try grant(organization, mail) == .askable)
    #expect(try grant(organization, mail + ["Mail-Advanced.ReadWrite"]) == .granted)
    #expect(try grant(organization, ["Mail.Read", "Mail-Advanced.ReadWrite"]) == .never)
    #expect(try grant(token("9188040d-6c67-4c5b-b112-36a45d0f9da0"), mail) == .never)
    #expect(try grant("EwB4A8l6BAAU-opaque", mail) == .never)
    #expect(try grant(token(nil), mail) == .never)
    #expect(provider.importGrant(Data("not tokens".utf8)) == .never)
    #expect(
      GraphMailProvider.refreshScopes(
        mail + ["https://graph.microsoft.com/Mail-Advanced.ReadWrite"]
      )
      .contains("Mail-Advanced.ReadWrite"))
  }
}
