import Foundation
import MailContent
import MailDomain

/// A folder of one connection, with the messages saved from it on this device.
/// Every saved message belongs to one folder, so the counts add up.
public struct CachedMailbox: Identifiable, Sendable {
  public enum Folder: Hashable, Sendable {
    case inbox, sent, drafts, archive
    case named(String)
    case spam, trash

    fileprivate var order: Int {
      switch self {
      case .inbox: 0
      case .sent: 1
      case .drafts: 2
      case .archive: 3
      case .named: 4
      case .spam: 5
      case .trash: 6
      }
    }

    // The manifest is read by programs, so it keeps one language.
    fileprivate var name: String {
      switch self {
      case .named(let name): name
      case .inbox: "Inbox"
      case .sent: "Sent"
      case .drafts: "Drafts"
      case .archive: "Archive"
      case .spam: "Spam"
      case .trash: "Trash"
      }
    }
  }

  public struct ID: Hashable, Sendable {
    public let connection: MailboxScope.Connection.ID
    public let folder: String

    public init(connection: MailboxScope.Connection.ID, folder: String) {
      self.connection = connection
      self.folder = folder
    }
  }

  public let id: ID
  public let folder: Folder
  public var messageIDs: [String] { messages.map(\.id) }
  public let address: String
  fileprivate let messages: [InboxMessage]
}

/// One confirmed export reads only the mailboxes selected in this account.
/// It writes the messages listed when it started; mail that arrives later is
/// left for the next one. Removing or replacing a connection fails the export.
public enum CachedMailExport {
  public struct Progress: Sendable {
    public let mailbox: CachedMailbox.ID
    public let written, total, bytes: Int

    public init(mailbox: CachedMailbox.ID, written: Int, total: Int, bytes: Int) {
      self.mailbox = mailbox
      self.written = written
      self.total = total
      self.bytes = bytes
    }
  }

  private struct Manifest: Encodable {
    let format: String
    var complete = true
    let content =
      "Cached plain text or message preview. Attachments and remote content are excluded."
    var mailboxes = [Mailbox]()
  }

  private struct Mailbox: Encodable {
    let address, name, file: String
    var messages = 0
    var previewsOnly = [Int]()
  }

  public static func mailboxes(in workers: [MailboxWorker]) async throws -> [CachedMailbox] {
    var result = [CachedMailbox]()
    for worker in workers { result += try await worker.cachedMailboxes() }
    return result
  }

  /// Writes only the mailboxes in `selected`, so one that appears after the person chose stays out.
  /// `unlocked` returns once the device may be unlocked; the export then tries again.
  public static func write(
    account: MailboxScope.Account, workers: [MailboxWorker],
    selected: Set<CachedMailbox.ID>,
    to destination: any MailExportDestination,
    unlocked: @Sendable () async throws -> Void = { throw MailboxFailure.locked },
    progress: @Sendable (Progress) -> Void = { _ in }
  ) async throws -> MailExportSummary {
    guard !workers.isEmpty, workers.allSatisfy({ $0.scope.account == account }),
      Set(workers.map { $0.scope.connection.id }).count == workers.count
    else { throw MailboxFailure.invalidated }
    let sources = try workers.map { try $0.exportSource }
    let connections = Dictionary(uniqueKeysWithValues: workers.map { ($0.scope.connection.id, $0) })
    guard selected.allSatisfy({ connections[$0.connection] != nil }) else {
      throw MailboxFailure.invalidated
    }
    var mailboxes = [CachedMailbox]()
    for worker in workers {
      mailboxes += try await unlocking(worker, unlocked) {
        try await worker.cachedMailboxes()
      }.filter { selected.contains($0.id) }
    }
    let total = mailboxes.reduce(0) { $0 + $1.messages.count }
    var manifest = Manifest(format: destination.format.rawValue.uppercased())
    var summary = MailExportSummary()
    var bytes = 0
    do {
      for (index, mailbox) in mailboxes.enumerated() {
        try Task.checkCancellation()
        guard let worker = connections[mailbox.id.connection] else {
          throw MailboxFailure.invalidated
        }
        let number = index + 1
        let file = try await unlocking(worker, unlocked) { try destination.beginMailbox(number) }
        manifest.mailboxes.append(
          Mailbox(address: mailbox.address, name: mailbox.folder.name, file: file))
        for message in mailbox.messages {
          try Task.checkCancellation()
          let position = manifest.mailboxes[index].messages + 1
          let (size, preview) = try await unlocking(worker, unlocked) {
            let body = CachedBody.decode(
              try await worker.exportSource.exportBody(id: message.id), id: message.id)
            let (bytes, preview) = try await export(message, body: body, as: destination.format)
            try destination.write(bytes, as: .message(mailbox: number, number: position))
            return (bytes.count, preview)
          }
          bytes += size
          summary.messages += 1
          manifest.mailboxes[index].messages = position
          if preview { manifest.mailboxes[index].previewsOnly.append(position) }
          progress(
            .init(mailbox: mailbox.id, written: summary.messages, total: total, bytes: bytes))
        }
      }
    } catch  where Task.isCancelled && summary.messages > 0 {
      manifest.complete = false
    }
    summary.complete = manifest.complete
    summary.mailboxes = manifest.mailboxes.count
    summary.sources = sources
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let encoded = try encoder.encode(manifest)
    if let worker = workers.first {
      // A cancelled export still lists the files it keeps.
      try await withTaskCancellationShield {
        try await unlocking(worker, unlocked) { try destination.write(encoded, as: .manifest) }
      }
    }
    return summary
  }

  // Neither the saved mail nor the protected export can be used once the device locks.
  private static func unlocking<Value>(
    _ worker: MailboxWorker, _ unlocked: () async throws -> Void,
    _ work: () async throws -> Value
  ) async throws -> Value {
    let texts = worker.savedTexts
    while true {
      do { return try await texts.forgettingOnceLocked(work) } catch MailboxFailure.locked {
      } catch {
        do {
          _ = try await texts.forgettingOnceLocked {
            try await worker.exportSource.exportSnapshot()
          }
        } catch MailboxFailure.locked {
          try await unlocked()
          continue
        } catch {}
        throw error
      }
      try await unlocked()
    }
  }

  private static func export(
    _ message: InboxMessage, body: CachedBody?, as format: MailExportFormat
  ) async throws -> (Data, Bool) {
    func recipients(_ key: String) -> [Draft.Recipient] {
      // The list projection combines To, Cc and Bcc for searching.
      guard let field = body?.headers?.correspondence?[key],
        let text = MIMEHeaders.unfolded(field)
      else { return [] }
      return Draft.Recipient.split(text).compactMap(Draft.Recipient.parse)
    }
    var text: String?
    if let body { text = try await readerBody(html: body.html, text: body.text).plainText }
    let plain = text?.isEmpty == false ? text : nil
    let bytes = try savedMessage(
      message, plainText: plain, to: recipients("to"), cc: recipients("cc"))
    return (format == .mbox ? try mboxEntry(bytes, of: message) : bytes, plain == nil)
  }
}

extension MailboxWorker {
  fileprivate nonisolated var exportSource: any MailExportSource {
    get throws {
      guard let source = mailbox as? any MailExportSource else { throw MailboxFailure.unavailable }
      return source
    }
  }

  fileprivate func cachedMailboxes() async throws -> [CachedMailbox] {
    let (address, base) = try await exportSource.exportSnapshot()
    guard !address.isEmpty, address.rangeOfCharacter(from: .controlCharacters) == nil,
      base.revision.scope == scope, scope.profile == nil || scope.profile == owner.profile,
      base.document != nil || base.revision.number == 0
    else { throw MailboxFailure.invalidated }
    let state: InboxState
    if imap != nil {
      var local = try IMAPState.decode(base.document)
      local.pending = nil
      local.transfers = nil
      state = local.snapshot()
    } else {
      var local = try InboxState.decode(base.document, owner: owner, graph: graph != nil)
      local.pending = nil
      local.transfers = nil
      state = local
    }
    // The Pins route covers every saved folder, including those outside the unified Inbox.
    var coverage = MailboxProjection.Coverage(scope: scope)
    coverage.folders = state.route(.pins, roles: [], choices: imap?.transport.imapChoices ?? [:])
    coverage.measure(state)
    coverage.revealed = coverage.pages
    let rows = try await savedRows(
      state, window: UUID(), allFolders: true, scan: true, previous: nil,
      coverage: &coverage)
    guard coverage.failedFolders.isEmpty else { throw MailboxFailure.unavailable }
    let folders = state.imap?.folders.resolving(imap?.transport.imapChoices ?? [:])
    return Dictionary(grouping: rows.values) { row in
      row.folder.flatMap { state.isGraph || folders != nil ? $0 : nil }
        ?? ["SPAM", "TRASH", "INBOX", "SENT", "DRAFT"].first(where: row.message.inView)
        ?? "ARCHIVE"
    }.map { key, rows in
      CachedMailbox(
        id: .init(connection: scope.connection.id, folder: key),
        folder: folder(key, roles: folders?.first { $0.name == key }?.roles, in: state),
        address: address, messages: rows.map(\.message).sorted { $0.id < $1.id })
    }.sorted {
      $0.folder.order == $1.folder.order
        ? $0.folder.name.localizedStandardCompare($1.folder.name) == .orderedAscending
        : $0.folder.order < $1.folder.order
    }
  }

  private func folder(_ key: String, roles: [String]?, in state: InboxState)
    -> CachedMailbox.Folder
  {
    if key == "INBOX" { return .inbox }
    let role: String? =
      roles.map { roles in
        ["sent", "drafts", "archive", "junk", "trash"].first(where: roles.contains)
      }
      ?? [
        "SENT": "sent", "DRAFT": "drafts", "ARCHIVE": "archive", "SPAM": "junk", "TRASH": "trash",
      ][key]
    switch role {
    case "sent": return .sent
    case "drafts": return .drafts
    case "archive": return .archive
    case "junk": return .spam
    case "trash": return .trash
    default: return .named(state.labels?.first { $0.id == key }?.name ?? key)
    }
  }
}
