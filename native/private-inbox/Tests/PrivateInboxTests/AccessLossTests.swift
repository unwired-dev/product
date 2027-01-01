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
      let gate = RegistrationOperationGate()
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
