import Foundation
import MailDomain
import MailEngine
import MailPresentation
import Testing

@MainActor private final class Storage: MailStorage {
  let mailboxes: [CachedMailbox]
  var clears: [Result<Void, any Error>] = []
  var unreadable: (any Error)?
  var reads = 0
  var requests = [(format: MailExportFormat, selected: Set<CachedMailbox.ID>)]()
  var exports: [@MainActor (@Sendable (CachedMailExport.Progress) -> Void) async throws -> Bool] =
    []

  init() async throws {
    mailboxes = try await CachedMailExport.mailboxes(in: SavedMail().workers)
  }

  func stored() async throws -> StoredMail {
    reads += 1
    if let unreadable { throw unreadable }
    return StoredMail(
      mailboxes, providers: ["gmail": "Gmail", "icloud": "iCloud Mail"],
      downloaded: 100 * reads, index: 10, clearable: 90
    ) { messages, _ in (1, messages.count * 10, messages.count * 25) }
  }

  func clear() async throws { try clears.removeFirst().get() }
  func folderName() throws -> String { "Unwired Mail Export \(requests.count + 1)" }

  func export(
    format: MailExportFormat, selected: Set<CachedMailbox.ID>,
    progress: @escaping @Sendable (CachedMailExport.Progress) -> Void
  ) async throws -> (folder: URL, summary: MailExportSummary) {
    requests.append((format, selected))
    let complete = try await exports.removeFirst()(progress)
    return (
      URL(filePath: "/export"), MailExportSummary(messages: 2, mailboxes: 1, complete: complete)
    )
  }
}

@MainActor struct StorageModelTests {
  private func opened() async throws -> (StorageModel, Storage) {
    let storage = try await Storage()
    let model = StorageModel(service: storage)
    await model.load()
    return (model, storage)
  }

  @Test func sizesAreCountedByMailboxUnderItsProvider() async throws {
    let (model, storage) = try await opened()
    let stored = try #require(model.stored)
    #expect(stored.mailboxes.map(\.id) == storage.mailboxes.map(\.id))
    #expect(Set(stored.mailboxes.map(\.account)) == ["Gmail", "iCloud Mail"])
    #expect(stored.downloaded == 100 && stored.index == 10 && stored.clearable == 90)
    #expect(stored.mailboxes.allSatisfy { $0.bytes == $0.messages * 25 })
    #expect(model.selectedMessages == 18 && model.selectedBytes == 180)
    #expect(model.folderName == "Unwired Mail Export 1" && !model.unreadable)
    let shared = StoredMail(
      storage.mailboxes, providers: ["gmail": "IMAP", "icloud": "IMAP"], downloaded: 0, index: 0,
      clearable: 0
    ) { _, _ in (0, 0, 0) }
    #expect(shared.mailboxes.allSatisfy { $0.account.contains("@") })
  }

  @Test func unreadableSizesCanBeReadAgain() async throws {
    let storage = try await Storage()
    storage.unreadable = MailboxFailure.locked
    let model = StorageModel(service: storage)
    await model.load()
    #expect(model.unreadable && model.stored == nil && !model.canClear && !model.canExport)
    storage.unreadable = nil
    await model.load()
    #expect(!model.unreadable && model.stored != nil && model.canClear && model.canExport)
  }

  @Test func clearingCountsAgainWhenMailArrivesAfterTheQuestion() async throws {
    let (model, storage) = try await opened()
    storage.clears = [.failure(MailboxFailure.conflict), .success(())]
    model.clear()
    #expect(model.clearing && !model.canClear && !model.canExport)
    model.clear()
    await model.task?.value
    #expect(storage.clears.isEmpty && model.failure == nil && !model.clearing)
    #expect(model.stored?.downloaded == 300, "The sizes are read again after clearing")
  }

  @Test func aFailedClearSaysSoAndShowsWhatIsLeft() async throws {
    let (model, storage) = try await opened()
    storage.clears = [.failure(MailboxFailure.invalidated)]
    model.clear()
    await model.task?.value
    #expect(model.failure == .clear(.changed) && model.stored?.downloaded == 200)
    storage.clears = Array(repeating: .failure(MailboxFailure.conflict), count: 4)
    model.clear()
    await model.task?.value
    #expect(model.failure == .clear(.other) && storage.clears.isEmpty)
  }

  @Test func anExportReportsProgressAndOpensItsFolder() async throws {
    let (model, storage) = try await opened()
    let mailbox = storage.mailboxes[0].id
    model.format = .eml
    model.excluded = [storage.mailboxes[1].id]
    let (written, progressed) = AsyncStream.makeStream(of: Void.self)
    storage.exports = [
      { progress in
        progress(.init(mailbox: mailbox, written: 1, total: 2, bytes: 5))
        for await _ in written { break }
        return true
      }
    ]
    model.startExport()
    #expect(model.exporting && !model.canClear && !model.canExport)
    while true {
      if case .running(let progress?) = model.export {
        #expect(progress.written == 1 && progress.total == 2 && progress.bytes == 5)
        #expect(model.mailbox(progress.mailbox)?.account == "Gmail")
        break
      }
      await Task.yield()
    }
    model.startExport()
    progressed.yield()
    await model.task?.value
    #expect(storage.requests.count == 1 && storage.requests[0].format == .eml)
    let chosen = Set(storage.mailboxes.map(\.id)).subtracting([storage.mailboxes[1].id])
    #expect(storage.requests[0].selected == chosen)
    guard case .done(let folder, let summary) = model.export else {
      Issue.record("The export did not finish")
      return
    }
    #expect(folder == URL(filePath: "/export") && summary.messages == 2)
    #expect(model.folderName == "Unwired Mail Export 2")
    model.leaveExport()
    #expect(!model.exporting && model.canExport)
  }

  @Test func aPauseDoesNotSlowTheEstimate() async throws {
    let storage = try await Storage()
    let mailbox = storage.mailboxes[0].id
    let start = ContinuousClock.now
    // One message a second, then an hour locked. Each pair is a progress and its time.
    var times = [0, 1, 2, 3, 3603].map { start + .seconds($0) }
    let model = StorageModel(service: storage) { times.count > 1 ? times.removeFirst() : times[0] }
    await model.load()
    storage.exports = [
      { progress in
        for written in 1...4 {
          progress(.init(mailbox: mailbox, written: written, total: 10, bytes: 1))
          while true {
            if case .running(let shown?) = model.export, shown.written == written { break }
            await Task.yield()
          }
          #expect(model.remaining == (written == 1 ? nil : .seconds(10 - written)))
        }
        return true
      }
    ]
    model.startExport()
    await model.task?.value
    #expect(model.remaining == nil)
  }

  @Test func aCancelledExportStartsOverWithoutAnError() async throws {
    let (model, storage) = try await opened()
    storage.exports = [
      { _ in
        while !Task.isCancelled { await Task.yield() }
        return false
      },
      { _ in
        while !Task.isCancelled { await Task.yield() }
        throw CancellationError()
      },
      // The last message was written before the cancellation arrived.
      { _ in true },
    ]
    for done in [false, false, true] {
      model.startExport()
      model.cancelExport()
      #expect(model.cancelling)
      await model.task?.value
      #expect(!model.cancelling && model.failure == nil && !model.exporting)
      if case .done = model.export { #expect(done) } else { #expect(!done) }
    }
  }

  @Test(arguments: [
    (CocoaError(.fileWriteOutOfSpace) as any Error, StorageModel.Failure.Reason.full),
    (POSIXError(.ENOSPC), .full), (MailboxFailure.invalidated, .changed),
    (MailboxFailure.unavailable, .other),
  ])
  func aFailedExportNamesItsReason(error: any Error, reason: StorageModel.Failure.Reason)
    async throws
  {
    let (model, storage) = try await opened()
    storage.exports = [{ _ in throw error }]
    model.startExport()
    await model.task?.value
    #expect(model.failure == .export(reason) && model.canExport)
    storage.exports = [{ _ in true }]
    model.startExport()
    #expect(model.failure == nil)
    await model.task?.value
  }
}
