import Foundation
import MailContent
import MailDomain
import MailEngine
import MailScenarios
@testable import AppleAdapters
import Testing

private extension LocalMailExport {
  static func save(
    in folder: URL, documents: URL, confirmedUnencrypted: Bool,
    generate: @Sendable (any MailExportDestination) async throws -> MailExportRevisions
  ) async throws -> URL {
    try await save(
      in: folder, documents: documents, staging: documents.appendingPathComponent("stage"),
      confirmedUnencrypted: confirmedUnencrypted,
      publish: { revisions, move in
        for (source, revision) in revisions {
          guard try await source.exportSnapshot().snapshot.revision == revision else {
            throw MailboxFailure.conflict
          }
        }
        try move()
      }, generate: generate)
  }
}

#if os(macOS)
  extension Outlook: MailExportSource {
    func exportSnapshot() async -> (address: String, snapshot: MailboxDocument) {
      ("work@example.test", await read())
    }

    func exportBody(id: String) -> String? { body(id: id, readOnly: true) }
  }

  extension IMAPFixture: MailExportSource {
    func exportSnapshot() -> (address: String, snapshot: MailboxDocument) {
      ("me@example.test", read())
    }
    func exportBody(id: String) -> String? { nil }
  }

  @Test func cachedMailSnapshotIncludesSavedGraphAndIMAPFolders() async throws {
    let graph = try Outlook()
    defer { Task { await graph.close() } }
    let imap = IMAPFixture(account: "test")
    let workers = [
      MailboxWorker(mailbox: graph, profile: "personal"),
      MailboxWorker(mailbox: imap, profile: "personal"),
    ]
    for worker in workers { try await worker.refresh() }
    let reads = await graph.bodyReads
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    let empty = IMAPFixture()
    let initial = try await LocalMailExport.save(
      in: root, documents: root, confirmedUnencrypted: true
    ) { output in
      try await CachedMailExport.write(
        account: empty.scope.account,
        mailboxes: [MailboxWorker(mailbox: empty, profile: "personal")], to: output)
    }
    #expect(
      try manager.contentsOfDirectory(atPath: initial.appendingPathComponent("mailbox-1").path)
        .isEmpty)
    let export = try await LocalMailExport.save(
      in: root, documents: root, confirmedUnencrypted: true
    ) { output in
      try await CachedMailExport.write(account: imap.scope.account, mailboxes: workers, to: output)
    }
    #expect(await graph.bodyReads == reads)
    #expect(
      try manager.contentsOfDirectory(atPath: export.appendingPathComponent("mailbox-1").path).count
        >= 4)
    let directory = export.appendingPathComponent("mailbox-2")
    let copies = try manager.contentsOfDirectory(atPath: directory.path)
    #expect(copies.count >= 2)
    let sent = try copies.map {
      try String(contentsOf: directory.appendingPathComponent($0), encoding: .utf8)
    }
    // IMAP's flattened recipients can include Bcc. Without cached headers
    // the export must not invent a visible recipient for the sent message.
    #expect(sent.contains { $0.contains("Subject: status") })
    #expect(!sent.contains { $0.contains("sam@example.org") })
  }
#endif

private actor OfflineMail: MailboxStore, MailExportSource {
  let scope: MailboxScope
  let source: MobileMailbox
  let document: String
  let bodies: [String: String]
  var revision = 1
  var change = false

  init(_ source: MobileMailbox) throws {
    self.source = source
    scope = MailboxScope(
      account: "test", connection: source.rawValue, epoch: "secret-epoch",
      generation: "private-generation", profile: "personal")
    let seed = try source.seed(tablet: false, search: false)
    // The Sent list flattens visible and blind addresses for search.
    let decoded = try JSONSerialization.jsonObject(with: Data(seed.document.utf8))
    var mailbox = try #require(decoded as? [String: Any])
    var messages = try #require(mailbox["messages"] as? [[String: Any]])
    messages[1]["labels"] = ["INBOX", "SENT"]
    messages[1]["unread"] = false
    messages[1]["recipients"] = ["to@example.test", "blind@example.test"]
    mailbox["messages"] = messages
    document = String(decoding: try JSONSerialization.data(withJSONObject: mailbox), as: UTF8.self)
    bodies = seed.bodies
  }

  func read() throws(MailboxFailure) -> MailboxDocument {
    Issue.record("Ordinary reads can issue a revocation query")
    throw .unavailable
  }

  func commit(document: String, expectedRevision: MailboxRevision) throws(MailboxFailure)
    -> MailboxRevision
  {
    Issue.record("The snapshot must not change the cache")
    throw .invalidated
  }

  func changeDuringExport() { change = true }
  func exportSnapshot() -> (address: String, snapshot: MailboxDocument) {
    (
      source.address,
      .init(revision: .init(scope: scope, number: revision), document: document, cacheOnly: true)
    )
  }

  func exportBody(id: String) -> String? {
    if change { revision += 1 }
    return id == "132" ? bodies[id] : nil
  }
}

@Test func cachedMailSnapshotIsReadableLocalAndAccountBound() async throws {
  let manager = FileManager.default
  let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let folder = root.appendingPathComponent("chosen")
  try manager.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? manager.removeItem(at: root) }
  let first = try OfflineMail(.gmail)
  let second = try OfflineMail(.icloud)
  let workers = [first, second].map { MailboxWorker(mailbox: $0, profile: "personal") }
  let account = first.scope.account
  let export = try await LocalMailExport.save(
    in: folder, documents: root, confirmedUnencrypted: true
  ) { output in
    try await CachedMailExport.write(account: account, mailboxes: workers, to: output)
  }
  struct Manifest: Decodable {
    struct Mailbox: Decodable {
      let address, directory: String
      let messages: Int
      let previewsOnly: [Int]
    }
    let mailboxes: [Mailbox]
  }
  let data = try Data(contentsOf: export.appendingPathComponent("manifest.json"))
  let manifest = try JSONDecoder().decode(Manifest.self, from: data)
  #expect(
    manifest.mailboxes.map(\.address) == [
      MobileMailbox.gmail.address, MobileMailbox.icloud.address,
    ])
  #expect(!String(decoding: data, as: UTF8.self).contains("secret-epoch"))
  #expect(manifest.mailboxes.map(\.messages) == [15, 3])
  var complete = 0
  for mailbox in manifest.mailboxes {
    #expect(mailbox.messages > 0)
    let location = export.appendingPathComponent(mailbox.directory)
    for index in 1...mailbox.messages {
      let bytes = try Data(contentsOf: location.appendingPathComponent("\(index).eml"))
      let permissions = try manager.attributesOfItem(
        atPath: location.appendingPathComponent("\(index).eml").path)
      #expect(permissions[.posixPermissions] as? Int == 0o600)
      let raw = String(decoding: bytes, as: UTF8.self)
      #expect(!raw.contains("private-generation"))
      #expect(!raw.contains("blind@example.test"))
      if mailbox.previewsOnly.contains(index) {
        #expect(!raw.contains("\r\nTo:") && !raw.contains("\r\nCc:"))
      }
      #expect(raw.contains("X-Unwired-Preview-Only: yes") == mailbox.previewsOnly.contains(index))
      let body = try MIMEMessage(bytes: bytes).presentation()
      #expect(!body.plainText.isEmpty)
      if !mailbox.previewsOnly.contains(index) {
        complete += 1
        #expect(body.plainText.contains("Jonas, bring the good camera."))
      }
    }
  }
  #expect(complete == 1)
  let other = MailboxScope(account: "other", connection: "gmail", epoch: nil, generation: "1")
  await #expect(throws: MailboxFailure.invalidated) {
    try await LocalMailExport.save(in: folder, documents: root, confirmedUnencrypted: true) {
      try await CachedMailExport.write(account: other.account, mailboxes: workers, to: $0)
    }
  }
  await #expect(throws: CancellationError.self) {
    try await LocalMailExport.save(in: folder, documents: root, confirmedUnencrypted: true) {
      output in
      try output.beginMailbox(1)
      try output.write(Data("partial".utf8), as: .message(mailbox: 1, number: 1))
      throw CancellationError()
    }
  }
  await first.changeDuringExport()
  await #expect(throws: MailboxFailure.conflict) {
    try await LocalMailExport.save(in: folder, documents: root, confirmedUnencrypted: true) {
      try await CachedMailExport.write(account: account, mailboxes: workers, to: $0)
    }
  }
  #expect(try manager.contentsOfDirectory(atPath: folder.path) == [export.lastPathComponent])
}

@Test func cachedMailSnapshotRequiresConfirmationAndLocalDestination() async throws {
  let manager = FileManager.default
  let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try manager.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? manager.removeItem(at: root) }
  let link = root.appendingPathComponent("escape")
  try manager.createSymbolicLink(at: link, withDestinationURL: manager.temporaryDirectory)
  for (folder, confirmed) in [
    (root, false), (link, true), (URL(string: "https://example.invalid")!, true),
  ] {
    await #expect(throws: MailboxFailure.invalidated) {
      try await LocalMailExport.save(in: folder, documents: root, confirmedUnencrypted: confirmed) {
        _ in
        Issue.record("No mail should have been read")
        throw MailboxFailure.invalidated
      }
    }
  }
}
