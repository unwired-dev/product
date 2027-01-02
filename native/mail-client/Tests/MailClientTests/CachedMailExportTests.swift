import Foundation
import MailContent
import MailDomain
import MailEngine
import MailScenarios
import Synchronization
import Testing

@testable import AppleAdapters

private let day = Date(timeIntervalSince1970: 1_797_465_600)  // 2026-12-17T00:00:00Z

private extension LocalMailExport {
  static func save(
    format: MailExportFormat = .eml, in documents: URL, confirmedUnencrypted: Bool = true,
    unlocked: @Sendable () async throws -> Void = { throw MailboxFailure.locked },
    publish:
      @Sendable (MailExportSummary, @escaping @Sendable () throws -> Void) async throws ->
      Void = { try $1() },
    generate: @Sendable (any MailExportDestination) async throws -> MailExportSummary
  ) async throws -> (folder: URL, summary: MailExportSummary) {
    try await save(
      format: format, date: day, documents: documents,
      staging: documents.deletingLastPathComponent().appending(path: "stage"),
      confirmedUnencrypted: confirmedUnencrypted, unlocked: unlocked, publish: publish,
      generate: generate)
  }
}

/// Documents with nothing in it, beside the staging folder.
private func withDocuments(_ work: (URL) async throws -> Void) async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let documents = root.appending(path: "Documents", directoryHint: .isDirectory)
  try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try await work(documents)
  let staged = root.appending(path: "stage").path
  #expect(
    try !FileManager.default.fileExists(atPath: staged) || names(in: URL(filePath: staged)).isEmpty)
}

private func names(in folder: URL) throws -> [String] {
  try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
}

private struct Manifest: Decodable {
  struct Mailbox: Decodable {
    let address, name, file: String
    let messages: Int
    let previewsOnly: [Int]
  }
  let format: String
  let complete: Bool
  let mailboxes: [Mailbox]

  init(in folder: URL) throws {
    let data = try Data(contentsOf: folder.appending(path: "manifest.json"))
    self = try JSONDecoder().decode(Manifest.self, from: data)
  }
}

#if os(macOS)
  extension Outlook: MailExportSource {
    func exportSnapshot() async -> (address: String, snapshot: MailboxDocument) {
      ("work@example.test", await read())
    }

    func exportBody(id: String) async -> String? { await bodyBeforeSave(id) }
  }

  extension IMAPFixture: MailExportSource {
    func exportSnapshot() async -> (address: String, snapshot: MailboxDocument) {
      ("me@example.test", await read())
    }
    func exportBody(id: String) throws -> String? { try body(id: id, readOnly: true) }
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
    let empty = IMAPFixture()
    try await withDocuments { documents in
      let initial = try await LocalMailExport.save(in: documents) { output in
        try await CachedMailExport.write(
          account: empty.scope.account,
          workers: [MailboxWorker(mailbox: empty, profile: "personal")], to: output)
      }
      #expect(initial.summary.messages == 0)
      #expect(try names(in: initial.folder) == ["manifest.json"])
      let (folder, summary) = try await LocalMailExport.save(in: documents) { output in
        try await CachedMailExport.write(account: imap.scope.account, workers: workers, to: output)
      }
      #expect(await graph.bodyReads == reads)
      let mailboxes = try Manifest(in: folder).mailboxes
      #expect(mailboxes.count == summary.mailboxes)
      #expect(mailboxes.filter { $0.address == "work@example.test" }.map(\.name).first == "Inbox")
      #expect(
        mailboxes.filter { $0.address == "work@example.test" }.reduce(0) { $0 + $1.messages } >= 4)
      let sent = try mailboxes.filter { $0.address == "me@example.test" }.flatMap { mailbox in
        let directory = folder.appending(path: mailbox.file)
        return try names(in: directory).map {
          try String(contentsOf: directory.appending(path: $0), encoding: .utf8)
        }
      }
      #expect(sent.count >= 2)
      // IMAP's flattened recipients can include Bcc. Without cached headers
      // the export must not invent a visible recipient for the sent message.
      #expect(sent.contains { $0.contains("Subject: status") })
      #expect(!sent.contains { $0.contains("sam@example.org") })
    }
  }
#endif

actor OfflineMail: MailboxStore, MailExportSource {
  let scope: MailboxScope
  let source: MobileMailbox
  let document: String
  let bodies: [String: String]
  var revision = 1
  var change = false
  // A destination that locks the device during a write cannot wait for this actor.
  private let locked = Mutex(false)

  init(_ source: MobileMailbox) throws {
    self.source = source
    scope = MailboxScope(
      account: "test", connection: .init(stringLiteral: source.rawValue), epoch: "secret-epoch",
      generation: "private-generation", profile: "personal")
    let seed = try source.seed(tablet: false)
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
  nonisolated func lock(_ locked: Bool) { self.locked.withLock { $0 = locked } }
  func exportSnapshot() throws -> (address: String, snapshot: MailboxDocument) {
    if locked.withLock({ $0 }) { throw MailboxFailure.locked }
    return (
      source.address,
      .init(revision: .init(scope: scope, number: revision), document: document, cacheOnly: true)
    )
  }

  func exportBody(id: String) throws -> String? {
    if locked.withLock({ $0 }) { throw MailboxFailure.locked }
    if change { revision += 1 }
    return id == "132" ? bodies[id] : nil
  }
}

/// Two mailboxes of one account, as the export reads them.
struct SavedMail {
  let first, second: OfflineMail
  let workers: [MailboxWorker]
  var account: MailboxScope.Account { first.scope.account }

  init() throws {
    first = try OfflineMail(.gmail)
    second = try OfflineMail(.icloud)
    workers = [first, second].map { MailboxWorker(mailbox: $0, profile: "personal") }
  }
}

extension CachedMailExport {
  /// Writes every mailbox.
  fileprivate static func write(
    account: MailboxScope.Account, workers: [MailboxWorker],
    to destination: any MailExportDestination,
    unlocked: @Sendable () async throws -> Void = { throw MailboxFailure.locked },
    progress: @Sendable (Progress) -> Void = { _ in }
  ) async throws -> MailExportSummary {
    try await write(
      account: account, workers: workers,
      selected: Set(try await mailboxes(in: workers).map(\.id)), to: destination,
      unlocked: unlocked, progress: progress)
  }
}

@Test func cachedMailSnapshotIsReadableLocalAndAccountBound() async throws {
  let mail = try SavedMail()
  try await withDocuments { documents in
    let (folder, summary) = try await LocalMailExport.save(in: documents) { output in
      try await CachedMailExport.write(account: mail.account, workers: mail.workers, to: output)
    }
    #expect(folder.lastPathComponent.wholeMatch(of: #/Unwired Mail Export 2026-12-1[67]/#) != nil)
    let data = try Data(contentsOf: folder.appending(path: "manifest.json"))
    let text = String(decoding: data, as: UTF8.self)
    #expect(!text.contains("secret-epoch") && !text.contains("private-generation"))
    let manifest = try Manifest(in: folder)
    #expect(manifest.format == "EML" && manifest.complete)
    let counts = Dictionary(grouping: manifest.mailboxes, by: \.address).mapValues {
      $0.reduce(0) { $0 + $1.messages }
    }
    #expect(counts == [MobileMailbox.gmail.address: 16, MobileMailbox.icloud.address: 3])
    #expect(summary.messages == 19 && summary.mailboxes == manifest.mailboxes.count)
    #expect(manifest.mailboxes.allSatisfy { $0.messages > 0 })
    var complete = 0
    for mailbox in manifest.mailboxes {
      for index in 1...mailbox.messages {
        let file = folder.appending(path: "\(mailbox.file)/\(index).eml")
        let bytes = try Data(contentsOf: file)
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(permissions[.posixPermissions] as? Int == 0o600)
        let raw = String(decoding: bytes, as: UTF8.self)
        #expect(!raw.contains("private-generation"))
        #expect(!raw.contains("blind@example.test"))
        if mailbox.previewsOnly.contains(index) {
          #expect(!raw.contains("\r\nTo:") && !raw.contains("\r\nCc:"))
        }
        #expect(raw.contains("X-Unwired-Preview-Only: yes") == mailbox.previewsOnly.contains(index))
        let body = try await MIMEMessage(bytes: bytes).presentation()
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
      try await LocalMailExport.save(in: documents) {
        try await CachedMailExport.write(account: other.account, workers: mail.workers, to: $0)
      }
    }
    #expect(try names(in: documents) == [folder.lastPathComponent])
  }
}

@Test func anMBOXExportHoldsEveryMessageOfAMailboxInOneFile() async throws {
  let mail = try SavedMail()
  try await withDocuments { documents in
    let (folder, _) = try await LocalMailExport.save(format: .mbox, in: documents) { output in
      try await CachedMailExport.write(account: mail.account, workers: mail.workers, to: output)
    }
    let manifest = try Manifest(in: folder)
    #expect(manifest.format == "MBOX")
    #expect(try names(in: folder) == (manifest.mailboxes.map(\.file) + ["manifest.json"]).sorted())
    var found = false
    for mailbox in manifest.mailboxes {
      let raw = try String(contentsOf: folder.appending(path: mailbox.file), encoding: .utf8)
      let separator =
        #/(?m)^From \S+ (Mon|Tue|Wed|Thu|Fri|Sat|Sun) [A-Z][a-z]{2} [ \d]\d \d\d:\d\d:\d\d \d{4}\n/#
      let messages = raw.split(separator: separator, omittingEmptySubsequences: false)
      #expect(messages.first?.isEmpty == true)
      #expect(messages.count - 1 == mailbox.messages)
      for message in messages.dropFirst() {
        #expect(message.hasSuffix("\n\n"))
        let body = try await MIMEMessage(bytes: Data(message.utf8)).presentation()
        #expect(!body.plainText.isEmpty)
        found = found || body.plainText.contains("Jonas, bring the good camera.")
      }
    }
    #expect(found)
  }
}

@Test func anExportWritesOnlySelectedMailboxesAndNumbersFoldersOfOneDay() async throws {
  let mail = try SavedMail()
  let mailboxes = try await CachedMailExport.mailboxes(in: mail.workers)
  #expect(Set(mailboxes.map(\.id)).count == mailboxes.count)
  let kept = try #require(mailboxes.last)
  try await withDocuments { documents in
    var folders = [String]()
    for _ in 1...3 {
      let (folder, summary) = try await LocalMailExport.save(in: documents) { output in
        try await CachedMailExport.write(
          account: mail.account, workers: mail.workers,
          selected: [kept.id], to: output)
      }
      #expect(summary.mailboxes == 1 && summary.messages == kept.messageIDs.count)
      folders.append(folder.lastPathComponent)
    }
    #expect(folders == [folders[0], folders[0] + " 2", folders[0] + " 3"])
  }
}

@Test func aChosenMailboxWhoseAccountWasDisconnectedFailsTheExport() async throws {
  let mail = try SavedMail()
  let selected = Set(try await CachedMailExport.mailboxes(in: mail.workers).map(\.id))
  try await withDocuments { documents in
    await #expect(throws: MailboxFailure.invalidated) {
      try await LocalMailExport.save(in: documents) { output in
        try await CachedMailExport.write(
          account: mail.account, workers: Array(mail.workers.dropLast()),
          selected: selected, to: output)
      }
    }
    let exported = try names(in: documents)
    #expect(exported.isEmpty)
  }
}

@Test(arguments: [
  ("2026-12-05T01:02:03Z", "Sat Dec  5 01:02:03 2026"),
  ("2026-12-15T01:02:03Z", "Tue Dec 15 01:02:03 2026"),
])
func anMBOXSeparatorPadsTheDayWithASpace(received: String, separator: String) throws {
  let message = InboxMessage(
    id: "1", thread: nil, sender: "Ana", address: "ana@example.test", subject: "Hi", preview: "",
    receivedAt: received, labels: [], recipients: nil, attachment: nil, list: nil)
  let entry = String(decoding: try mboxEntry(Data(), of: message), as: UTF8.self)
  #expect(entry.hasPrefix("From \(message.address) \(separator)\n"))
}

@Test func newMailDuringAnExportWaitsForTheNextOne() async throws {
  let mail = try SavedMail()
  await mail.first.changeDuringExport()
  try await withDocuments { documents in
    let (folder, summary) = try await LocalMailExport.save(in: documents) {
      try await CachedMailExport.write(account: mail.account, workers: mail.workers, to: $0)
    }
    #expect(try summary.messages == 19 && Manifest(in: folder).complete)
  }
}

@Test func aCancelledExportKeepsItsFilesAndIsMarkedIncomplete() async throws {
  let mail = try SavedMail()
  try await withDocuments { documents in
    let (folder, summary) = try await Task {
      try await LocalMailExport.save(in: documents) { output in
        try await CachedMailExport.write(
          account: mail.account, workers: mail.workers, to: output,
          progress: {
            #expect($0.total == 19 && $0.bytes > 0)
            if $0.written == 2 { withUnsafeCurrentTask { $0?.cancel() } }
          })
      }
    }.value
    #expect(!summary.complete && summary.messages == 2)
    let manifest = try Manifest(in: folder)
    #expect(!manifest.complete)
    #expect(manifest.mailboxes.reduce(0) { $0 + $1.messages } == 2)
  }
  try await withDocuments { documents in
    await #expect(throws: CancellationError.self) {
      try await Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await LocalMailExport.save(in: documents) {
          try await CachedMailExport.write(account: mail.account, workers: mail.workers, to: $0)
        }
      }.value
    }
    let left = try names(in: documents)
    #expect(left.isEmpty)
  }
}

private struct FullDisk: MailExportDestination {
  let base: any MailExportDestination
  var format: MailExportFormat { base.format }
  func beginMailbox(_ number: Int) throws -> String { try base.beginMailbox(number) }
  func write(_ bytes: Data, as file: MailExportFile) throws {
    if case .message(_, 2) = file { throw CocoaError(.fileWriteOutOfSpace) }
    try base.write(bytes, as: file)
  }
}

@Test func aFullDiskLeavesNoExport() async throws {
  let mail = try SavedMail()
  try await withDocuments { documents in
    let error = await #expect(throws: CocoaError.self) {
      try await LocalMailExport.save(in: documents) {
        try await CachedMailExport.write(
          account: mail.account, workers: mail.workers, to: FullDisk(base: $0))
      }
    }
    #expect(error?.code == .fileWriteOutOfSpace)
    let left = try names(in: documents)
    #expect(left.isEmpty)
  }
}

@Test func anExportWaitsWhileTheDeviceIsLocked() async throws {
  let mail = try SavedMail()
  let waits = Mutex(0)
  let unlocked: @Sendable () async throws -> Void = {
    waits.withLock { $0 += 1 }
    mail.first.lock(false)
  }
  try await withDocuments { documents in
    let (_, summary) = try await LocalMailExport.save(
      in: documents, unlocked: unlocked,
      publish: { _, move in
        if waits.withLock({ $0 }) == 1 { throw MailboxFailure.locked }
        try move()
      }
    ) { output in
      try await CachedMailExport.write(
        account: mail.account,
        workers: mail.workers, to: LockingDisk(base: output, mail: mail.first), unlocked: unlocked)
    }
    #expect(summary.complete && summary.messages == 19)
    #expect(waits.withLock { $0 } == 2)
  }
}

@Test func anExportWaitsWhenTheDeviceLocksBeforeItsFirstFile() async throws {
  let mail = try SavedMail()
  let selected = Set(try await CachedMailExport.mailboxes(in: mail.workers).map(\.id))
  mail.second.lock(true)
  try await withDocuments { documents in
    let (_, summary) = try await LocalMailExport.save(in: documents) { output in
      try await CachedMailExport.write(
        account: mail.account, workers: mail.workers, selected: selected, to: output,
        unlocked: { mail.second.lock(false) })
    }
    #expect(summary.complete && summary.messages == 19)
  }
}

/// Protected files refuse writes once the device locks, with an error of their own.
private final class LockingDisk: MailExportDestination {
  let base: any MailExportDestination
  let mail: OfflineMail
  let locked = Mutex(false)
  var format: MailExportFormat { base.format }

  init(base: any MailExportDestination, mail: OfflineMail) {
    self.base = base
    self.mail = mail
  }

  func beginMailbox(_ number: Int) throws -> String { try base.beginMailbox(number) }
  func write(_ bytes: Data, as file: MailExportFile) throws {
    if case .message(1, 2) = file,
      locked.withLock({
        let first = !$0; $0 = true; return first
      })
    {
      mail.lock(true)
      throw CocoaError(.fileWriteNoPermission)
    }
    try base.write(bytes, as: file)
  }
}

@Test func aPublishedExportSurvivesALostAnswer() async throws {
  let mail = try SavedMail()
  try await withDocuments { documents in
    let (folder, _) = try await LocalMailExport.save(
      in: documents,
      publish: { _, move in
        try move()
        throw CancellationError()
      }
    ) { try await CachedMailExport.write(account: mail.account, workers: mail.workers, to: $0) }
    #expect(try names(in: documents) == [folder.lastPathComponent])
    await #expect(throws: MailboxFailure.invalidated) {
      try await LocalMailExport.save(
        in: documents, publish: { _, _ in throw MailboxFailure.invalidated }
      ) { try await CachedMailExport.write(account: mail.account, workers: mail.workers, to: $0) }
    }
    #expect(try names(in: documents) == [folder.lastPathComponent])
  }
}

@Test func cachedMailSnapshotRequiresConfirmationAndLocalDestination() async throws {
  try await withDocuments { documents in
    for (folder, confirmed) in [
      (documents, false), (URL(string: "https://example.invalid")!, true),
    ] {
      await #expect(throws: MailboxFailure.invalidated) {
        try await LocalMailExport.save(in: folder, confirmedUnencrypted: confirmed) { _ in
          Issue.record("No mail should have been read")
          throw MailboxFailure.invalidated
        }
      }
    }
  }
}
