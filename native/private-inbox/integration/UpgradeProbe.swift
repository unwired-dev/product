import AppleAdapters
import Foundation
import MailDomain
import MailEngine
@testable import PrivateInbox

// Only the signed StorageHost probe links this entry point. No provider or backend is available.
@MainActor private final class Offline: GoogleRegistrationProvider {
  func signIn(mail: Bool, hint: String?, settings: Bool) async throws -> GoogleRegistrationIdentity
  {
    fatalError("Unexpected sign-in")
  }
  func refresh(_ credential: Data) async throws -> GoogleRegistrationIdentity {
    throw URLError(.notConnectedToInternet)
  }
  func verifyGmail(_ identity: GoogleRegistrationIdentity) async throws -> GmailRegistrationReceipt
  {
    fatalError("Unexpected verification")
  }
  func gmail(
    _ identity: GoogleRegistrationIdentity, url: URL, body: Data?, contentType: String,
    method: String
  ) async throws -> (Int, Data) {
    fatalError("Unexpected provider request")
  }
}

@main @MainActor struct UpgradeProbe {
  static let owner = "synthetic-account"
  static let receipt = GmailRegistrationReceipt(
    subject: "synthetic-subject", address: "from@example.invalid")
  static let id = MailboxConnection.id(receipt)
  static let bytes = Data("Synthetic attachment".utf8)
  static let asset = "asset001"

  static func reply(_ object: [String: Any]) throws {
    try FileHandle.standardOutput.write(
      contentsOf: JSONSerialization.data(withJSONObject: object) + Data([10]))
  }

  static func main() async throws {
    let args = CommandLine.arguments
    guard Bundle.main.bundleIdentifier == "dev.unwired.storage-probe.StorageHost",
      args.count == 3, let run = UUID(uuidString: args[1])
    else { throw PrivateInboxError.unavailable }
    let mode = args[2]
    let name = "dev.unwired.upgrade." + run.uuidString
    let folder = URL.applicationSupportDirectory.appending(path: name)
    let keys = DeviceKeychain(service: name + ".google-registration")
    let database = DeviceKeychain(service: name + ".database")
    let cache = PrivateInboxStore(directory: folder, service: name)
    if mode == "cleanup" {
      try keys.remove("registration")
      try database.remove("encryption-key")
      if FileManager.default.fileExists(atPath: folder.path) {
        try FileManager.default.removeItem(at: folder)
      }
      return
    }

    #if BRIDGE
      let runtime = PrivateInboxStore.Runtime.bridge
    #elseif SWIFT_CLIENT
      let runtime = PrivateInboxStore.Runtime.swift
    #endif
    let staging = PrivateInboxStore.Staging(temporary: folder.appending(path: "staging"))
    let deployment =
      mode == "deployment" ? "https://other.invalid" : "https://synthetic.example.invalid"
    func acquire(_ selected: PrivateInboxStore.Runtime) async throws {
      _ = try await PrivateInboxStore.acquire(
        selected, staging: staging,
        acknowledgedRemoval: {
          try RegistrationStore.load(
            keys: keys, deployment: deployment, clientID: "synthetic-client",
            requireCompatible: true)?.accountRemoval?.acknowledged == true
        }
      ) { cache }
    }
    let store = RegistrationStore(
      keys: keys, deployment: deployment,
      clientID: "synthetic-client", provider: Offline(), mailCache: cache,
      connect: { _, _, _ in fatalError("Unexpected backend request") })
    if mode == "blocked" {
      do { try await acquire(runtime) } catch PrivateInboxError.unavailable { return }
      fatalError("Second writer admitted")
    }
    let files = ["drafts.enc", "draft-assets/" + asset, "mailboxes/\(id)/mailbox.enc"]
      .map { folder.appending(path: $0) }
    func snapshot() throws -> [Data] { try files.map { try Data(contentsOf: $0) } }
    if mode == "deployment" {
      let before = try keys.read("registration")
      let ciphertext = try snapshot()
      do { try await acquire(runtime) } catch RegistrationError.unavailable {
        guard before != nil, try keys.read("registration") == before, try snapshot() == ciphertext
        else { throw PrivateInboxError.invalidStore }
        return
      }
      fatalError("Changed deployment admitted")
    }
    if mode == "missing" || mode == "future" {
      let abandoned = [
        staging.recoveryKeyExports, staging.messagePDFExports, staging.pickedDraftFiles,
        folder.appending(path: "attachments"),
        folder.appending(path: "mail-export-staging"),
      ]
      for url in abandoned {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try bytes.write(to: url.appending(path: "abandoned"))
      }
      let before = try snapshot()
      let key = try database.read("encryption-key")
      precondition((key == nil) == (mode == "missing"))
      do { try await acquire(runtime) } catch let error as PrivateInboxError {
        guard error == (mode == "missing" ? .unavailable : .invalidStore),
          abandoned.allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) }),
          try snapshot() == before, try database.read("encryption-key") == key
        else { throw error }
        return
      }
      fatalError("Incompatible installation admitted")
    }
    if mode == "acknowledge" {
      // Fixture for a process killed after acknowledgement and before local cleanup.
      var saved = try store.saved()
      guard saved.accountRemoval?.acknowledged == false else {
        throw PrivateInboxError.invalidStore
      }
      saved.accountRemoval?.acknowledged = true
      try store.save(saved)
      return
    }
    try await acquire(runtime)
    do {
      try await acquire(runtime == .swift ? .bridge : .swift)
      fatalError("Second runtime admitted")
    } catch PrivateInboxError.unavailable {}
    if mode == "resume" {
      guard case .removing("signOut", true) = try SessionVault(store).state(),
        files.allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) }),
        try database.read("encryption-key") == nil
      else { throw PrivateInboxError.invalidStore }
      try await store.purge(notice: "signed-out")
      guard try keys.read("registration") == nil else { throw PrivateInboxError.invalidStore }
      return
    }
    _ = try store.load(requireCompatible: true)
    store.verifiedMailboxes.insert(id)
    #if BRIDGE
      if mode == "seed" {
        guard try store.load() == nil else { throw PrivateInboxError.conflict }
        try store.save(
          SavedRegistration(
            deployment: store.deployment, clientID: store.clientID,
            deviceIdentifier: "installation", subject: "synthetic", identityCredential: Data([1]),
            product: ProductRegistrationReceipt(
              productAccountId: owner, trustedDeviceId: "device",
              trustedDeviceCredential: "synthetic"),
            mailboxes: [MailboxConnection(credential: Data([2]), receipt: receipt, epoch: "epoch")])
        )
        _ = try cache.importDraftAsset(owner: owner, id: asset, bytes: bytes, pending: false)
      }
    #endif
    let saved = try store.saved()
    guard saved.product?.trustedDeviceId == "device", saved.connection(id)?.epoch == "epoch",
      saved.connection(id)?.credential == Data([2])
    else { throw PrivateInboxError.invalidStore }
    let generation = store.mailboxGeneration(id).uuidString
    if mode == "lose-key" || mode == "pending" {
      if mode == "pending" { try store.recordRemoval(.signOut) }
      try database.remove("encryption-key")
      return
    }
    if mode == "new-mailbox" {
      let opened = try await store.readMailbox(id, requireOwner: true)
      _ = try await store.commitMailbox(
        connection: id, address: receipt.address, expectedRevision: opened.revision,
        document: #"{"version":2,"messages":[]}"#, generation: generation)
      return
    }
    if mode == "new-schema" {
      let opened = try cache.openDraftDocument(owner: owner)
      _ = try await store.commitDrafts(
        owner: owner, expectedRevision: opened.revision,
        document: #"{"version":2,"drafts":[]}"#, keep: [asset])
      return
    }
    #if BRIDGE
      guard mode == "seed" || mode == "rollback" else { throw PrivateInboxError.unavailable }
      let drafts = try await store.openDrafts()
      let mailbox = try await store.openMailbox(id)
      try reply(["connection": id, "drafts": drafts, "mailbox": mailbox])
      struct Commit: Decodable {
        let expected: Int
        let document: String
        let keep: [String]?
      }
      func next() throws -> Commit {
        guard let input = readLine() else { throw PrivateInboxError.unavailable }
        return try JSONDecoder().decode(Commit.self, from: Data(input.utf8))
      }
      let commit = try next()
      if mode == "rollback" {
        do {
          _ = try await store.commitDrafts(
            owner: owner, expectedRevision: 1, document: "{}", keep: [])
          fatalError("Restored stale queue")
        } catch PrivateInboxError.conflict {}
      }
      _ = try await store.commitDrafts(
        owner: owner, expectedRevision: commit.expected,
        document: commit.document, keep: commit.keep ?? [])
      try reply(["drafts": try await store.openDrafts()])
      let update = try next()
      let written = try await store.commitMailbox(
        connection: id, address: receipt.address,
        expectedRevision: update.expected, document: update.document, generation: generation)
      try reply(["mailbox": written])
    #elseif SWIFT_CLIENT
      let adapter = AppleSession(SessionVault(store))
      guard case .account(let session) = try adapter.state() else {
        throw PrivateInboxError.unavailable
      }
      guard let draft = Draft.ID(rawValue: "draft"),
        let connection = MailboxScope.Connection.ID(rawValue: id)
      else { throw PrivateInboxError.invalidStore }
      let account = session.account
      let repository = DraftRepository(try adapter.drafts(account: account))
      let editor = try await repository.open(id: draft, profile: "default")
      var value = editor.value
      guard let file = value.attachments?.first, try await editor.bytes(for: file) == bytes,
        value.subject == (mode == "upgrade" ? "Original" : "Rollback")
      else { throw PrivateInboxError.invalidStore }
      let mailbox = try adapter.mailbox(
        account: account, connection: connection, profile: "default")
      let worker = MailboxWorker(mailbox: mailbox, profile: "default")
      let inbox = try await worker.open(profile: "default")
      var snapshots = inbox.snapshots.makeAsyncIterator()
      let snapshot = await snapshots.next()
      let outbox = try repository.outbox()
      let entries = try await outbox.list(profile: "default")
      guard entries.map(\.id.rawValue) == ["handoff", "uncertain", "queued"] else {
        throw PrivateInboxError.invalidStore
      }
      if mode == "upgrade" {
        guard let row = snapshot?.rows.first, row.message.subject == "Offline",
          entries.map(\.state) == [.sending, .unknown, .queued]
        else { throw PrivateInboxError.invalidStore }
        _ = try await worker.archive(row, in: inbox)
        value.subject = "Swift"
        try editor.edit(value)
        _ = try await editor.save()
        await outbox.resume()
        outbox.pause()
      } else {
        guard mode == "verify", snapshot?.rows.isEmpty == true,
          entries.map(\.state) == [.unknown, .unknown, .queued]
        else { throw PrivateInboxError.invalidStore }
      }
      await worker.close(inbox)
      try reply([
        "drafts": try await store.openDrafts(), "mailbox": try await store.openMailbox(id),
      ])
      // Keep ownership while the runner attempts to launch the other binary.
      guard readLine() == "exit" else { throw PrivateInboxError.unavailable }
    #endif
  }
}
