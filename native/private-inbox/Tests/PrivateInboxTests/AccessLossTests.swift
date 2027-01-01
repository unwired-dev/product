import Foundation
import Synchronization
import Testing

@testable import PrivateInbox

/// Counts the losses of one connection, as a mailbox worker that keeps decrypted text hears them.
final class LossCount: Sendable {
  private let losses: AccessLosses
  private let heard = Mutex(0)
  var count: Int { heard.withLock { $0 } }

  init(_ losses: AccessLosses) {
    self.losses = losses
    losses.observe { [weak self] in self?.heard.withLock { $0 += 1 } }
  }
}

extension PrivateInboxTests {
  @MainActor final class TwoMailboxes {
    let keychain = RecordingKeychain()
    let google = SyntheticGoogleRegistrationProvider()
    let microsoft = SyntheticMicrosoftMailProvider()
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let store: RegistrationStore
    let gate = RegistrationOperationGate()
    let gmail: GmailMailboxAccess
    let outlook: GmailMailboxAccess
    let gmailLosses: LossCount
    let outlookLosses: LossCount

    init() async throws {
      let keys = DeviceKeychain(
        service: "dev.unwired.access-loss.tests.\(UUID().uuidString)",
        items: .init(keychain, available: false))
      google.scopes = [RegistrationStore.gmailScope]
      microsoft.scopes = ["Mail.ReadWrite", "Mail.Send", "User.Read", "offline_access"]
      let backend = SyntheticProductSyncBackend()
      let lock = Availability()
      store = RegistrationStore(
        keys: keys, deployment: "https://synthetic.example.invalid", clientID: "synthetic-client",
        provider: google, microsoft: microsoft, productSync: backend.backend,
        deviceRevoked: { _ in false }, transport: { try backend.transport($0) },
        mailCache: PrivateInboxStore(
          directory: directory, service: keys.service, items: .init(keychain, available: false),
          protectedDataAvailable: { lock.value.withLock { $0 } }),
        connect: { identity, device, _ in
          try backend.connect("account-" + identity.subject, device: device)
        })
      availability = lock
      _ = try await store.signIn()
      _ = try await store.authorizeGmail()
      _ = try await store.signInMailbox(nil, suggest: true, provider: .microsoftGraph)
      let id = try #require(try await store.verifyMailbox()["connection"] as? String)
      try await store.retryMailboxCleanup()
      try store.storeMailbox()
      let account = try store.mailboxAccount(id).productAccountId
      gmail = try GmailMailboxAccess(
        store: store, gate: gate, account: account,
        connection: MailboxConnection.id(subject: google.subject))
      outlook = try GmailMailboxAccess(
        store: store, gate: gate, account: account, connection: id, provider: .microsoftGraph)
      gmailLosses = LossCount(gmail.losses)
      outlookLosses = LossCount(outlook.losses)
    }

    final class Availability: Sendable { let value = Mutex(true) }
    let availability: Availability

    func lock(_ locked: Bool) { availability.value.withLock { $0 = !locked } }
    func clear() { try? FileManager.default.removeItem(at: directory) }

    /// A sign-in that holds the registration until `dismissed` hears that the person closed it.
    func signIn(until dismissed: AsyncStream<Void>) -> () async -> Void {
      { [gate] in
        let held = AsyncStream<Void>.makeStream()
        Task {
          await gate.perform {
            held.continuation.yield()
            for await _ in dismissed { break }
          }
        }
        for await _ in held.stream { break }
      }
    }
  }

  enum LocalWork: CaseIterable {
    case read, exportSnapshot, exportBody, publishExport, segment, commit, categories, savedBodies
    case bodies, body, cache, save, exportURL

    @MainActor func callAsFunction(_ mailbox: GmailMailboxAccess) async throws {
      switch self {
      case .read: _ = try await mailbox.read()
      case .exportSnapshot: _ = try await mailbox.exportSnapshot()
      case .exportBody: _ = try await mailbox.exportBody(id: "1")
      case .publishExport: try await mailbox.publishExport([mailbox]) {}
      case .segment: _ = try await mailbox.segment("history-1.enc")
      case .commit:
        _ = try await mailbox.commit(
          document: "{}", expectedRevision: 0, generation: mailbox.generation)
      case .categories: _ = try await mailbox.categories()
      case .savedBodies: _ = try await mailbox.savedBodies(["1"])
      case .bodies: _ = try await mailbox.bodies(["1"])
      case .body: _ = try await mailbox.body(id: "1")
      case .cache:
        _ = try await mailbox.cache("{}", id: "1", preflight: false, protectedIDs: [], revision: 0)
      case .save: _ = try await mailbox.save(name: "a", bytes: Data(), message: "1", protecting: [])
      case .exportURL: _ = try await mailbox.exportURL(UUID().uuidString)
      }
    }
  }

  // Any work on the saved mail can be the first to find the lock, and it concerns every mailbox.
  // Only the removal of a file also works on a locked device.
  @Test(.timeLimit(.minutes(1)), arguments: LocalWork.allCases)
  @MainActor func workThatFindsTheDeviceLockedTellsEveryMailbox(work: LocalWork) async throws {
    let mailboxes = try await TwoMailboxes()
    defer { mailboxes.clear() }
    mailboxes.lock(true)
    _ = try? await work(mailboxes.gmail)
    #expect(mailboxes.gmailLosses.count > 0 && mailboxes.outlookLosses.count > 0)
  }

  // The registration can be locked too, which work that asks a server finds first.
  @Test(.timeLimit(.minutes(1)))
  @MainActor func workThatCannotReadTheRegistrationTellsEveryMailbox() async throws {
    let mailboxes = try await TwoMailboxes()
    defer { mailboxes.clear() }
    let (gmail, outlook) = (mailboxes.gmail, mailboxes.outlook)
    mailboxes.keychain.lock(true)
    let works: [() async throws -> Void] = [
      { _ = try await gmail.request(.labels) }, { _ = try await gmail.source(id: "1") },
      { _ = try await gmail.pullCategories(["1"]) }, { _ = try gmail.exportStaging() },
      { _ = await outlook.importsMIME() }, { _ = try await outlook.source(id: "1") },
    ]
    for (index, work) in works.enumerated() {
      let (first, second) = (mailboxes.gmailLosses.count, mailboxes.outlookLosses.count)
      try? await work()
      #expect(mailboxes.gmailLosses.count > first, "work \(index)")
      #expect(mailboxes.outlookLosses.count > second, "work \(index)")
    }
  }

  // Google refuses access with a reply, and its usage limit with the same status.
  @Test(.timeLimit(.minutes(1)), arguments: [(401, ""), (403, ""), (403, "rateLimitExceeded")])
  @MainActor func aGmailReplyThatRefusesAccessTellsOnlyItsMailbox(
    status: Int, reason: String
  ) async throws {
    let mailboxes = try await TwoMailboxes()
    defer { mailboxes.clear() }
    let gmail = mailboxes.gmail
    mailboxes.google.gmailResponse = (
      status, Data(#"{"error":{"errors":[{"reason":"\#(reason)"}]}}"#.utf8)
    )
    let works: [() async throws -> Void] = [
      { _ = try await gmail.request(.labels) }, { _ = try await gmail.source(id: "1") },
    ]
    for (index, work) in works.enumerated() {
      let before = mailboxes.gmailLosses.count
      try? await work()
      #expect((mailboxes.gmailLosses.count > before) == reason.isEmpty, "work \(index)")
    }
    #expect(mailboxes.outlookLosses.count == 0)
  }

  // The grant can turn out to belong to another address.
  @Test(.timeLimit(.minutes(1)))
  @MainActor func aGmailProfileOfAnotherAddressTellsOnlyItsMailbox() async throws {
    let mailboxes = try await TwoMailboxes()
    defer { mailboxes.clear() }
    mailboxes.google.gmailResponse = (200, Data(#"{"emailAddress":"other@example.org"}"#.utf8))
    _ = try? await mailboxes.gmail.request(.profile)
    #expect(mailboxes.gmailLosses.count > 0 && mailboxes.outlookLosses.count == 0)
  }

  // Google can name another account's addresses for the grant, and the saved mail can be another's.
  @Test(.timeLimit(.minutes(1)))
  @MainActor func mailOfAnotherAddressTellsOnlyItsMailbox() async throws {
    let mailboxes = try await TwoMailboxes()
    defer { mailboxes.clear() }
    let gmail = mailboxes.gmail
    mailboxes.google.gmailResponse = (
      200, Data(#"{"sendAs":[{"sendAsEmail":"other@example.org","isPrimary":true}]}"#.utf8)
    )
    await #expect(throws: PrivateInboxError.mailboxInvalidated) {
      _ = try await gmail.acceptedAliases()
    }
    #expect(mailboxes.gmailLosses.count > 0)
    _ = try #require(mailboxes.store.mailCache).commitMailbox(
      connection: gmail.connection, address: "other@example.org", subject: "other",
      expectedRevision: 0, document: "{}")
    for work in [LocalWork.read, .exportSnapshot, .commit] {
      let before = mailboxes.gmailLosses.count
      await #expect(throws: PrivateInboxError.mailboxInvalidated) { try await work(gmail) }
      #expect(mailboxes.gmailLosses.count > before, "\(work)")
    }
    #expect(mailboxes.outlookLosses.count == 0)
  }

  // The outbox and each launch verify the grant apart from any mail request.
  @Test(.timeLimit(.minutes(1)))
  @MainActor func aGrantThatDoesNotVerifyTellsOnlyItsMailbox() async throws {
    let mailboxes = try await TwoMailboxes()
    defer { mailboxes.clear() }
    let (gmail, outlook) = (mailboxes.gmail.connection, mailboxes.outlook.connection)
    let vault = SessionVault(mailboxes.store)
    mailboxes.google.scopes = []
    await #expect(throws: RegistrationError.declined) { try await vault.verify(gmail) }
    #expect(mailboxes.gmailLosses.count > 0 && mailboxes.outlookLosses.count == 0)
    let before = mailboxes.gmailLosses.count
    mailboxes.microsoft.subject = "another-account"
    await #expect(throws: RegistrationError.unavailable) { try await vault.verify(outlook) }
    #expect(mailboxes.outlookLosses.count > 0 && mailboxes.gmailLosses.count == before)
    // The refusal counts even when the device cannot save it.
    mailboxes.keychain.failNextUpdate()
    #expect(throws: (any Error).self) { try vault.mark(gmail, cached: false, refused: true) }
    #expect(mailboxes.gmailLosses.count > before)
  }

  // The status of an answer arrives before its text, which a closed reader or a lost connection
  // can cut off. The provider then hears only an error.
  @Test(.timeLimit(.minutes(1)), arguments: [200, 401, 403], [false, true])
  @MainActor func aRefusalWhoseTextIsCutOffTellsOnlyItsMailbox(
    status: Int, oversized: Bool
  ) async throws {
    let mailboxes = try await TwoMailboxes()
    defer { mailboxes.clear() }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [CutOffHTTP.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let request: () async -> Void = {
      await #expect(throws: GmailRequestInterrupted.self) {
        _ = try await GmailTransport.send(
          token: nil, url: URL(string: "https://example.invalid/\(status)")!, body: nil,
          session: session, limit: oversized ? 1 : 2)
      }
    }
    mailboxes.google.beforeGmail = request
    mailboxes.google.gmailFailure = GmailRequestInterrupted()
    _ = try? await mailboxes.gmail.source(id: "1")
    #expect((mailboxes.gmailLosses.count > 0) == (status != 200))
    #expect(mailboxes.outlookLosses.count == 0)
    let before = mailboxes.gmailLosses.count
    mailboxes.microsoft.duringGraph = request
    mailboxes.microsoft.graphReply = { _, _, _ in throw GmailRequestInterrupted() }
    _ = try? await mailboxes.outlook.source(id: "1")
    #expect((mailboxes.outlookLosses.count > 0) == (status != 200))
    #expect(mailboxes.gmailLosses.count == before)
  }

  // A sign-in holds the registration for as long as the person leaves it open.
  @Test(.timeLimit(.minutes(1)), arguments: [false, true], [false, true])
  @MainActor func aRefusalWaitsForNoOpenSignIn(microsoft: Bool, renewing: Bool) async throws {
    let mailboxes = try await TwoMailboxes()
    defer { mailboxes.clear() }
    let gate = mailboxes.gate
    let dismissed = AsyncStream<Void>.makeStream()
    let signIn = mailboxes.signIn(until: dismissed.stream)
    if renewing {
      mailboxes.google.beforeRefresh = signIn
      mailboxes.google.refreshFailure = RegistrationError.gmailUnavailable
      mailboxes.microsoft.beforeRefresh = signIn
      mailboxes.microsoft.refreshFailure = RegistrationError.gmailUnavailable
    } else {
      mailboxes.google.beforeGmail = signIn
      mailboxes.google.gmailResponse = (401, Data())
      mailboxes.microsoft.duringGraph = signIn
      mailboxes.microsoft.graphReply = { _, _, _ in (401, Data()) }
    }
    let (mailbox, losses) =
      microsoft
      ? (mailboxes.outlook, mailboxes.outlookLosses) : (mailboxes.gmail, mailboxes.gmailLosses)
    let request = Task { try await mailbox.source(id: "1") }
    while gate.waiting.isEmpty { await Task.yield() }
    #expect(losses.count > 0)
    dismissed.continuation.yield()
    _ = try? await request.value
  }

  // Nor does an answer that names another account.
  @Test(.timeLimit(.minutes(1)), arguments: [false, true])
  @MainActor func anotherAddressWaitsForNoOpenSignIn(aliases: Bool) async throws {
    let mailboxes = try await TwoMailboxes()
    defer { mailboxes.clear() }
    let (gmail, gate) = (mailboxes.gmail, mailboxes.gate)
    let dismissed = AsyncStream<Void>.makeStream()
    mailboxes.google.beforeGmail = mailboxes.signIn(until: dismissed.stream)
    mailboxes.google.gmailResponse = (
      200,
      Data(
        (aliases
          ? #"{"sendAs":[{"sendAsEmail":"other@example.org","isPrimary":true}]}"#
          : #"{"emailAddress":"other@example.org"}"#).utf8)
    )
    let request = Task {
      if aliases {
        _ = try await gmail.acceptedAliases()
      } else {
        _ = try await gmail.request(.profile)
      }
    }
    while gate.waiting.isEmpty { await Task.yield() }
    #expect(mailboxes.gmailLosses.count > 0 && mailboxes.outlookLosses.count == 0)
    dismissed.continuation.yield()
    _ = try? await request.value
  }

  // The account's own address, in any case, is no refusal.
  @Test(.timeLimit(.minutes(1)))
  @MainActor func theMailboxOwnAddressTellsNothing() async throws {
    let mailboxes = try await TwoMailboxes()
    defer { mailboxes.clear() }
    mailboxes.google.gmailResponse = (200, Data(#"{"emailAddress":"Same@example.invalid"}"#.utf8))
    _ = try await mailboxes.gmail.request(.profile)
    mailboxes.google.gmailResponse = (
      200,
      Data(
        #"{"sendAs":[{"sendAsEmail":"Same@example.invalid","isPrimary":true},{"sendAsEmail":"b@example.org"}]}"#
          .utf8)
    )
    _ = try await mailboxes.gmail.acceptedAliases()
    #expect(mailboxes.gmailLosses.count == 0)
  }

  // A renewal can succeed without the mail in its grant.
  @Test(.timeLimit(.minutes(1)))
  @MainActor func aGrantRenewedWithoutTheMailTellsOnlyItsMailbox() async throws {
    let mailboxes = try await TwoMailboxes()
    defer { mailboxes.clear() }
    _ = try? await mailboxes.gmail.source(id: "1")
    _ = try? await mailboxes.outlook.source(id: "1")
    #expect(mailboxes.gmailLosses.count == 0 && mailboxes.outlookLosses.count == 0)
    mailboxes.google.scopes = []
    _ = try? await mailboxes.gmail.source(id: "1")
    #expect(mailboxes.gmailLosses.count > 0 && mailboxes.outlookLosses.count == 0)
    let before = mailboxes.gmailLosses.count
    mailboxes.microsoft.scopes = ["User.Read", "offline_access"]
    _ = try? await mailboxes.outlook.source(id: "1")
    #expect(mailboxes.outlookLosses.count > 0 && mailboxes.gmailLosses.count == before)
  }

  // The device can lock between the read of the registration and its update.
  @Test(.timeLimit(.minutes(1)))
  @MainActor func anUpdateThatFindsTheDeviceLockedTellsEveryMailbox() async throws {
    let mailboxes = try await TwoMailboxes()
    defer { mailboxes.clear() }
    mailboxes.keychain.failNextUpdate(.locked)
    #expect(throws: PrivateInboxError.locked) {
      try mailboxes.store.save(try mailboxes.store.saved())
    }
    #expect(mailboxes.gmailLosses.count > 0 && mailboxes.outlookLosses.count > 0)
  }

  // The verification can end for another reason once it knows the account.
  @Test(.timeLimit(.minutes(1)))
  @MainActor func aCancelledVerificationStillComparesTheAccounts() async throws {
    let mailboxes = try await TwoMailboxes()
    defer { mailboxes.clear() }
    let vault = SessionVault(mailboxes.store), id = mailboxes.outlook.connection
    mailboxes.microsoft.subject = "another-account"
    let verifying = Task { try await vault.verify(id) }
    mailboxes.microsoft.beforeVerify = { verifying.cancel() }
    await #expect(throws: RegistrationError.unavailable) { try await verifying.value }
    #expect(mailboxes.outlookLosses.count > 0 && mailboxes.gmailLosses.count == 0)
  }

  // A reader that closed meanwhile does not hide the answer.
  @Test(.timeLimit(.minutes(1)), arguments: [401, 403], [false, true])
  @MainActor func aMicrosoftReplyThatRefusesAccessTellsOnlyItsMailbox(
    status: Int, cancelled: Bool
  ) async throws {
    let mailboxes = try await TwoMailboxes()
    defer { mailboxes.clear() }
    let (outlook, microsoft) = (mailboxes.outlook, mailboxes.microsoft)
    microsoft.graphReply = { _, _, _ in (status, Data()) }
    let url = "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages"
    let works: [@MainActor () async throws -> Void] = [
      { _ = try await outlook.graph(.read(url)) }, { _ = try await outlook.source(id: "1") },
    ]
    for (index, work) in works.enumerated() {
      let before = mailboxes.outlookLosses.count
      let task = Task { try await work() }
      if cancelled { microsoft.duringGraph = { task.cancel() } }
      try? await task.value
      #expect(mailboxes.outlookLosses.count > before, "work \(index)")
    }
    #expect(mailboxes.gmailLosses.count == 0)
  }

  // An account whose grant leaves out the categories still reads its mail.
  @Test(.timeLimit(.minutes(1)))
  @MainActor func microsoftCanRefuseTheCategoriesAlone() async throws {
    let mailboxes = try await TwoMailboxes()
    defer { mailboxes.clear() }
    mailboxes.microsoft.graphReply = { _, _, _ in (403, Data()) }
    let reply = try await mailboxes.outlook.graph(
      .read("https://graph.microsoft.com/v1.0/me/outlook/masterCategories"))
    #expect(reply.status == 403 && mailboxes.outlookLosses.count == 0)
  }

  // Each provider refuses a token that it no longer renews.
  @Test(.timeLimit(.minutes(1)))
  @MainActor func aGrantThatIsNotRenewedTellsOnlyItsMailbox() async throws {
    let mailboxes = try await TwoMailboxes()
    defer { mailboxes.clear() }
    mailboxes.google.refreshFailure = RegistrationError.gmailUnavailable
    _ = try? await mailboxes.gmail.source(id: "1")
    #expect(mailboxes.gmailLosses.count > 0 && mailboxes.outlookLosses.count == 0)
    let before = mailboxes.gmailLosses.count
    mailboxes.microsoft.refreshFailure = RegistrationError.gmailUnavailable
    _ = try? await mailboxes.outlook.source(id: "1")
    #expect(mailboxes.outlookLosses.count > 0 && mailboxes.gmailLosses.count == before)
  }
}

extension PrivateInboxTests {
  enum LateRefusal: CaseIterable { case gmail, outlook, otherAccount }

  // The renewed grant no longer reads this mailbox, but the provider says so after the launch
  // stopped waiting for it.
  @Test(.timeLimit(.minutes(1)), arguments: LateRefusal.allCases)
  @MainActor func aLateRefusalOfTheMailTellsItsMailbox(refusal: LateRefusal) async throws {
    let mailboxes = try await TwoMailboxes()
    defer { mailboxes.clear() }
    let (google, microsoft) = (mailboxes.google, mailboxes.microsoft)
    let (refused, other) =
      refusal == .gmail
      ? (mailboxes.gmailLosses, mailboxes.outlookLosses)
      : (mailboxes.outlookLosses, mailboxes.gmailLosses)
    let provider = refusal == .gmail ? MailProvider.gmail : .microsoftGraph
    let id = try #require(
      try mailboxes.store.saved().connections.first { $0.receipt.mailProvider == provider }?.id)
    let vault = SessionVault(mailboxes.store)
    vault.verificationLimit = .milliseconds(50)
    var held: CheckedContinuation<Void, Never>?
    let hold = { await withCheckedContinuation { held = $0 } }
    (google.beforeVerify, microsoft.beforeVerify) = (hold, hold)
    switch refusal {
    case .gmail: google.gmailAvailable = false
    case .outlook: microsoft.mailboxAvailable = false
    case .otherAccount: microsoft.subject = "another-account"
    }
    await #expect(throws: URLError.self) { try await vault.verify(id, bounded: true) }
    #expect(refused.count == 0)
    try #require(held).resume()
    let end = ContinuousClock.now + .seconds(5)
    while refused.count == 0, .now < end { try await Task.sleep(for: .milliseconds(5)) }
    #expect(refused.count == 1 && other.count == 0)
  }
}

/// Answers with the status that the URL names and one byte more than a limit of 1, and then loses
/// the connection. Without a type, URLSession holds the answer back to guess one from its text.
private final class CutOffHTTP: URLProtocol, @unchecked Sendable {
  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let response = HTTPURLResponse(
      url: request.url!, statusCode: Int(request.url!.lastPathComponent)!,
      httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "application/json", "Content-Length": "2"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data([1, 2]))
    client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
  }
  override func stopLoading() {}
}
