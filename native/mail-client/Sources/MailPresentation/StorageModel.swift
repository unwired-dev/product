import Foundation
import MailDomain
import MailEngine
import Observation

/// What the mail of one account takes on this device.
public struct StoredMail {
  public struct Mailbox: Identifiable {
    public let id: CachedMailbox.ID
    /// The provider, or the address when two accounts share a provider.
    public let account: String
    public let folder: CachedMailbox.Folder
    public let messages, attachments: Int
    /// The message text, which is what an export reads.
    public let bodies: Int
    /// Adds the attachments.
    public let bytes: Int

    public init(
      id: CachedMailbox.ID, account: String, folder: CachedMailbox.Folder, messages: Int,
      attachments: Int, bodies: Int, bytes: Int
    ) {
      self.id = id
      self.account = account
      self.folder = folder
      self.messages = messages
      self.attachments = attachments
      self.bodies = bodies
      self.bytes = bytes
    }
  }

  public let mailboxes: [Mailbox]
  /// Message bodies and attachments.
  public let downloaded: Int
  /// The message lists, which search reads.
  public let index: Int
  /// Less than `downloaded` while an attachment is open.
  public let clearable: Int

  public init(
    _ mailboxes: [CachedMailbox], providers: [MailboxScope.Connection.ID: String],
    downloaded: Int, index: Int, clearable: Int,
    usage: ([String], MailboxScope.Connection.ID) -> (attachments: Int, bodies: Int, bytes: Int)
  ) {
    let names = Dictionary(grouping: providers.keys) { providers[$0] }
    self.init(
      mailboxes: mailboxes.map { mailbox in
        let provider = providers[mailbox.id.connection]
        let used = usage(mailbox.messageIDs, mailbox.id.connection)
        return Mailbox(
          id: mailbox.id,
          account: provider.flatMap { names[$0]?.count == 1 ? $0 : nil } ?? mailbox.address,
          folder: mailbox.folder, messages: mailbox.messageIDs.count,
          attachments: used.attachments, bodies: used.bodies, bytes: used.bytes)
      }, downloaded: downloaded, index: index, clearable: clearable)
  }

  public init(mailboxes: [Mailbox], downloaded: Int, index: Int, clearable: Int) {
    self.mailboxes = mailboxes
    self.downloaded = downloaded
    self.index = index
    self.clearable = clearable
  }
}

public protocol MailStorage {
  func stored() async throws -> StoredMail
  /// Removes what the last `stored()` counted, or throws `.conflict` if that has changed.
  func clear() async throws
  func folderName() throws -> String
  func export(
    format: MailExportFormat, selected: Set<CachedMailbox.ID>,
    progress: @escaping @Sendable (CachedMailExport.Progress) -> Void
  ) async throws -> (folder: URL, summary: MailExportSummary)
}

/// Storage & Export in Privacy & Data. One model outlives the page, so an export keeps running
/// while the person does something else in the app.
@Observable public final class StorageModel {
  public enum Export {
    case ready
    case running(CachedMailExport.Progress?)
    case done(folder: URL, MailExportSummary)
  }

  public enum Failure: Equatable {
    public enum Reason { case full, changed, other }
    case clear(Reason), export(Reason)
  }

  public private(set) var stored: StoredMail?
  /// The sizes could not be read.
  public private(set) var unreadable = false
  public private(set) var clearing = false
  public private(set) var export = Export.ready
  public private(set) var cancelling = false
  /// The folder of the next export, or of the one that is running.
  public private(set) var folderName = ""
  public private(set) var remaining: Duration?
  public var failure: Failure?
  public var format = MailExportFormat.mbox
  public var excluded = Set<CachedMailbox.ID>()
  package private(set) var task: Task<Void, Never>?
  private let service: any MailStorage
  private let now: () -> ContinuousClock.Instant
  private var loads = 0

  public init(service: any MailStorage, now: @escaping () -> ContinuousClock.Instant = { .now }) {
    self.service = service
    self.now = now
  }

  public var exporting: Bool { if case .running = export { true } else { false } }
  public var canClear: Bool { !clearing && !exporting && stored?.clearable ?? 0 > 0 }
  public var canExport: Bool { !clearing && !exporting && selectedMessages > 0 }
  public var selected: [StoredMail.Mailbox] {
    stored?.mailboxes.filter { !excluded.contains($0.id) } ?? []
  }
  public var selectedMessages: Int { selected.reduce(0) { $0 + $1.messages } }
  /// Without attachments, which an export leaves out.
  public var selectedBytes: Int { selected.reduce(0) { $0 + $1.bodies } }

  public func mailbox(_ id: CachedMailbox.ID) -> StoredMail.Mailbox? {
    stored?.mailboxes.first { $0.id == id }
  }

  /// Reads the sizes and the name of the next folder.
  public func load() async {
    guard !clearing, !exporting else { return }
    if let name = try? service.folderName() { folderName = name }
    await measure()
  }

  public func clear() {
    guard canClear else { return }
    clearing = true
    failure = nil
    task = Task {
      defer { clearing = false }
      do {
        // Mail can be downloaded between the question and its answer. The person agreed to clear
        // every downloaded copy, so count again and clear those too.
        var attempts = 3
        while true {
          do {
            try await service.clear()
            break
          } catch MailboxFailure.conflict where attempts > 0 {
            attempts -= 1
            stored = try await service.stored()
          }
        }
      } catch { failure = .clear(reason(error)) }
      // A clear that failed may still have removed some copies.
      await measure()
    }
  }

  public func startExport() {
    guard canExport else { return }
    export = .running(nil)
    cancelling = false
    remaining = nil
    failure = nil
    let (format, selected) = (format, Set(selected.map(\.id)))
    let (updates, report) = AsyncStream.makeStream(
      of: CachedMailExport.Progress.self, bufferingPolicy: .bufferingNewest(1))
    let observation = Task {
      var last = now()
      var active = Duration.zero
      for await progress in updates {
        let time = now()
        // A locked or suspended device writes nothing, which says nothing about the speed.
        active += min(time - last, .seconds(1))
        last = time
        guard exporting else { return }
        export = .running(progress)
        remaining =
          active < .seconds(2)
          ? nil : active * (progress.total - progress.written) / max(progress.written, 1)
      }
    }
    task = Task {
      let result: Result<(folder: URL, summary: MailExportSummary), any Error>
      do {
        result = .success(
          try await service.export(format: format, selected: selected) { report.yield($0) })
      } catch { result = .failure(error) }
      report.finish()
      await observation.value
      finish(result)
      if let name = try? service.folderName(), !exporting { folderName = name }
    }
  }

  /// Keeps the files written so far.
  public func cancelExport() {
    guard exporting, !cancelling else { return }
    cancelling = true
    task?.cancel()
  }

  /// The next visit starts over.
  public func leaveExport() {
    if case .done = export { export = .ready }
  }

  /// The account is gone.
  public func close() { task?.cancel() }

  private func finish(_ result: Result<(folder: URL, summary: MailExportSummary), any Error>) {
    switch result {
    // The last message can be written before the cancellation arrives.
    case .success(let (folder, summary)) where summary.complete:
      export = .done(folder: folder, summary)
    case .success: export = .ready
    case .failure(let error):
      export = .ready
      if !cancelling { failure = .export(reason(error)) }
    }
    cancelling = false
    remaining = nil
  }

  private func measure() async {
    loads += 1
    let load = loads
    do {
      let stored = try await service.stored()
      guard load == loads else { return }
      self.stored = stored
      unreadable = false
      excluded.formIntersection(stored.mailboxes.map(\.id))
    } catch {
      guard load == loads, !Task.isCancelled else { return }
      unreadable = true
    }
  }

  private func reason(_ error: any Error) -> Failure.Reason {
    switch error {
    case CocoaError.fileWriteOutOfSpace, POSIXError.ENOSPC: .full
    case MailboxFailure.invalidated: .changed
    default: .other
    }
  }
}
