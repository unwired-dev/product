import Foundation
import MailContent
import MailDomain
import Synchronization

// A move into another provider's Mailbox Connection of the same Profile, queued on the source
// (ADR 0015, cross-provider Move). It copies the source's bytes into the destination folder and
// only then queues the source's move to Trash: two ordered steps, never one transaction.
struct Transfer: Codable, Equatable, Sendable {
  struct Destination: Codable, Equatable, Sendable {
    let account, profile, folder: String
    let connection: MailboxScope.Connection.ID
    let epoch: String?
  }

  // The destination folder before the first APPEND. Only a copy at or above `uidNext` is ours:
  // the folder may already hold the same message, delivered to both accounts.
  struct Mark: Codable, Equatable, Sendable {
    let uidValidity, uidNext: UInt32
  }

  let id: UUID
  let owner: MailboxOwner
  let message: InboxMessage
  let destination: Destination
  var mark: Mark?
  var attempts = 0
  var blocked: Bool?

  var isBlocked: Bool { blocked == true || attempts >= 5 }

  var valid: Bool {
    attempts >= 0 && !destination.folder.isEmpty && destination.account == owner.account
      && destination.profile == owner.profile && destination.connection != owner.connection
      && mark.map { $0.uidValidity > 0 && $0.uidNext > 0 } != false
  }
}

// Every live worker that takes copies registers itself when it is made, so a queued move finds
// its destination at once, even before any window opens.
final class TransferPeers: Sendable {
  static let shared = TransferPeers()
  private struct Entry { weak var worker: MailboxWorker? }
  private let entries = Mutex([[String]: [Entry]]())

  func add(_ worker: MailboxWorker) {
    entries.withLock { entries in
      entries = entries.compactMapValues { list in
        let live = list.filter { $0.worker != nil }
        return live.isEmpty ? nil : live
      }
      entries[[worker.scope.account.id, worker.scope.connection.id.rawValue], default: []].append(
        Entry(worker: worker))
    }
  }

  // The newest live session worker: a reauthorized connection's replacement wins over the worker
  // it retires. Callers still check that it receives the move's generation and Profile.
  func worker(_ destination: Transfer.Destination) -> MailboxWorker? {
    // Load each weak reference once: a lazy view would read it again after it may have cleared.
    entries.withLock { entries in
      for entry in (entries[[destination.account, destination.connection.rawValue]] ?? [])
        .reversed()
      {
        if let worker = entry.worker { return worker }
      }
      return nil
    }
  }
}

private enum TransferFailure: Error { case renumbered }

// The destination side: an IMAP connection takes a byte-for-byte APPEND.
extension MailboxWorker {
  nonisolated var takesCopies: Bool { imap != nil }

  // The same Product Account, connection generation and Profile the move was queued for.
  nonisolated func receives(_ destination: Transfer.Destination) -> Bool {
    takesCopies && scope.account.id == destination.account
      && scope.connection.id == destination.connection
      && scope.connection.epoch == destination.epoch && owner.profile == destination.profile
  }

  // Selectable folders a moved message can go to, on a server whose Undo can move the copy to a
  // trustworthy Trash. Drafts, All Mail and Trash itself are left out.
  func copyFolders() async -> [String] {
    guard let imap else { return [] }
    // A connection no window has opened reads its saved folders.
    var saved = published?.imap
    if saved == nil { saved = try? await read(displayOnly: true).1.imap }
    guard let state = saved, state.capabilities?.moves == true else { return [] }
    // A Trash chosen at setup counts as Trash even without its LIST attribute.
    let folders = state.folders.resolving(imap.transport.imapChoices)
    guard folders.unique("trash") != nil else { return [] }
    return folders.filter {
      $0.selectable && Set($0.roles).isDisjoint(with: ["drafts", "all", "trash"])
    }.map(\.name)
  }

  // Undo can still move a copy out of this folder into Trash.
  func trashes(_ folder: String) async -> Bool {
    await copyFolders().contains { $0.utf8.elementsEqual(folder.utf8) }
  }

  func copyMark(_ folder: String) async throws -> Transfer.Mark {
    guard let imap else { throw MailboxFailure.invalidated }
    let selection: IMAPReader.Selection = try await imap.session { session in
      // A folder the server no longer lists is a definite refusal, not a retry.
      guard
        try await session.listing().folders.contains(where: {
          $0.selectable && $0.name.utf8.elementsEqual(folder.utf8)
        })
      else { throw IMAPFailure.missingFolder }
      return try await session.read(.examine(folder))
    }
    guard selection.uidValidity > 0, selection.uidNext > 0 else {
      throw MailboxFailure.unavailable
    }
    return .init(uidValidity: selection.uidValidity, uidNext: selection.uidNext)
  }

  // Our copy is a Message-ID match at or above the mark. A renumbered folder proves nothing.
  func findCopy(_ folder: String, messageID: String, mark: Transfer.Mark) async throws -> UInt32? {
    guard let imap else { throw MailboxFailure.invalidated }
    // A refused search proves nothing about an earlier APPEND: leave the move unresolved.
    let matches: IMAPReader.Matches
    do {
      matches = try await imap.session { try await $0.read(.sent(folder, messageID: messageID)) }
    } catch IMAPFailure.rejected, IMAPFailure.missingFolder {
      throw MailboxFailure.unavailable
    }
    try matches.validate(limit: 2)
    guard matches.uidValidity == mark.uidValidity else { throw TransferFailure.renumbered }
    return matches.uids.filter { $0 >= mark.uidNext }.min()
  }

  // The read state, star and received date come along; labels and the Thread stay behind.
  func appendCopy(_ bytes: Data, to folder: String, of message: InboxMessage, mark: Transfer.Mark)
    async throws -> UInt32?
  {
    guard let imap else { throw MailboxFailure.invalidated }
    var flags = [IMAPRequest.Flag]()
    if !message.unread { flags.append(.seen) }
    if message.labels.contains("STARRED") { flags.append(.flagged) }
    let date =
      (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(message.receivedAt))
      ?? (try? Date.ISO8601FormatStyle().parse(message.receivedAt))
    struct Receipt: Decodable { let uid, uidValidity: UInt32? }
    let reply: Receipt = try await imap.session {
      try await $0.read(.append(folder, message: bytes, flags: flags, date: date))
    }
    guard let uid = reply.uid, reply.uidValidity == mark.uidValidity, uid >= mark.uidNext else {
      return nil
    }
    return uid
  }

  // Undo queues only the copy this move made, by its UID, for this connection's Trash.
  func trashCopy(_ uid: UInt32, of transfer: Transfer) async throws {
    guard let mark = transfer.mark, imap != nil else { throw MailboxFailure.invalidated }
    let folder = transfer.destination.folder
    let message = transfer.message
    let copy = IMAPState.Message(
      id: "\(mark.uidValidity).\(uid).\(folder)", folder: folder, uidValidity: mark.uidValidity,
      uid: uid, sender: message.sender, address: message.address, subject: message.subject,
      preview: message.preview, receivedAt: message.receivedAt, unread: message.unread)
    try await changeIMAP { state in
      try state.enqueue(
        .trash, id: UUID(), message: copy, owner: owner,
        choices: imap?.transport.imapChoices ?? [:])
    }
  }
}

// The source side: Gmail serves a message's original bytes.
extension MailboxWorker {
  nonisolated var readsSource: Bool { graph == nil && imap == nil && mailbox is any GmailSource }

  public func transfer(
    _ row: Row, in inbox: Inbox, to target: MailboxWorker, folder: String
  ) async throws -> UUID {
    let folders = await target.copyFolders()
    guard readsSource, target.takesCopies, target.scope.account == scope.account,
      target.scope.connection.id != scope.connection.id, target.owner.profile == owner.profile,
      (target.scope.profile ?? owner.profile) == owner.profile,
      folders.contains(where: { $0.utf8.elementsEqual(folder.utf8) }), !row.message.isDraft
    else { throw MailboxFailure.invalidated }
    try validate(row, in: inbox)
    let destination = Transfer.Destination(
      account: target.scope.account.id, profile: owner.profile, folder: folder,
      connection: target.scope.connection.id, epoch: target.scope.connection.epoch)
    let id = UUID()
    // A refusal reaches the window that asked, even after the move returned.
    refusalOrigins[id] = inbox.id
    do {
      try await update(expectedRevision: row.searchRevision) { state in
        // Search and history rows of a message still in the Inbox resolve as well as cached ones.
        guard let message = row.current(in: state),
          message.inView("INBOX"), !message.isDraft,
          state.pending?.contains(where: { $0.message.id == message.id }) != true
        else { throw MailboxFailure.invalidated }
        let item = Transfer(id: id, owner: owner, message: message, destination: destination)
        guard item.valid else { throw MailboxFailure.invalidated }
        state.transfers = (state.transfers ?? []) + [item]
      }
    } catch {
      refusalOrigins[id] = nil
      throw error
    }
    return id
  }

  // Before an APPEND could have been sent, Undo drops the move. After the copy, it restores the
  // source from Trash and queues our copy for the destination's Trash. Nothing is expunged.
  func permitsTransferUndo(_ id: UUID) async -> Bool {
    if let done = moved[id] {
      guard let target = TransferPeers.shared.worker(done.transfer.destination),
        target.receives(done.transfer.destination)
      else { return false }
      return await target.trashes(done.transfer.destination.folder)
    }
    return (try? await read().1.transfers?.contains { $0.id == id && $0.mark == nil }) == true
  }

  func undoTransfer(_ id: UUID) async throws {
    guard let done = moved[id] else {
      try await update { state in
        guard let index = state.transfers?.firstIndex(where: { $0.id == id && $0.mark == nil })
        else { throw MailboxFailure.invalidated }
        state.transfers?.remove(at: index)
      }
      refusalOrigins[id] = nil
      return
    }
    let transfer = done.transfer
    guard let target = TransferPeers.shared.worker(transfer.destination),
      target.receives(transfer.destination), await target.trashes(transfer.destination.folder)
    else { throw MailboxFailure.unavailable }
    try await update { state in
      try state.validate(transfer.message)
      state.pending =
        (state.pending ?? []) + [
          Pending(
            id: UUID(), owner: owner, message: transfer.message,
            action: .init(kind: .restore, add: ["INBOX"], remove: ["TRASH"]))
        ]
    }
    // A failure here leaves the Undo available: a second restore of a restored message is a no-op.
    try await target.trashCopy(done.uid, of: transfer)
    moved[id] = nil
  }

  // Retry starts the attempts again; discard leaves the source where it is.
  func recoverTransfer(_ id: UUID, _ action: Recovery) async throws -> Bool {
    guard try await read().1.transfers?.contains(where: { $0.id == id }) == true else {
      return false
    }
    try await update { state in
      guard let index = state.transfers?.firstIndex(where: { $0.id == id && $0.isBlocked })
      else { throw MailboxFailure.invalidated }
      switch action {
      case .retry:
        state.transfers?[index].attempts = 0
        state.transfers?[index].blocked = nil
      case .discard: state.transfers?.remove(at: index)
      }
    }
    if action == .discard { refusalOrigins[id] = nil }
    return true
  }

  func dispatchTransfers() async throws {
    guard readsSource else { return }
    for item in try await read().1.transfers ?? [] where !item.isBlocked {
      guard let target = TransferPeers.shared.worker(item.destination) else {
        // An unreachable destination counts as a failed attempt, so the move can block for the
        // person to retry or discard instead of hiding the message indefinitely.
        var waited = item
        waited.attempts += 1
        do { try await replace(item, with: waited) } catch let failure as MailboxFailure
          where [.deviceRevoked, .cancelled].contains(failure)
        { throw failure } catch is CancellationError { throw CancellationError() } catch {}
        continue
      }
      do {
        try await run(item, into: target)
      } catch let failure as MailboxFailure where [.deviceRevoked, .cancelled].contains(failure) {
        throw failure
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // The attempt is recorded. The next reconnect reconciles before any new APPEND.
      }
    }
  }

  private func replace(_ before: Transfer, with after: Transfer?) async throws {
    try await update { state in
      guard let index = state.transfers?.firstIndex(of: before) else {
        throw MailboxFailure.invalidated
      }
      if let after { state.transfers?[index] = after } else { state.transfers?.remove(at: index) }
    }
  }

  private func refuse(_ item: Transfer) async throws {
    try await update(rejection: item.id) { state in
      guard let index = state.transfers?.firstIndex(of: item) else {
        throw MailboxFailure.invalidated
      }
      state.transfers?.remove(at: index)
    }
  }

  private func run(_ transfer: Transfer, into target: MailboxWorker) async throws {
    let destination = transfer.destination
    guard target.receives(destination) else { return try await refuse(transfer) }
    var item = transfer
    item.attempts += 1
    try await replace(transfer, with: item)
    guard let source = mailbox as? any GmailSource else { throw MailboxFailure.invalidated }
    let bytes = try await source.source(id: item.message.id)
    guard let messageID = Self.transferID(bytes) else { return try await refuse(item) }
    let folder = destination.folder
    var uid: UInt32?
    do {
      if let mark = item.mark {
        uid = try await target.findCopy(folder, messageID: messageID, mark: mark)
      } else {
        let marked = item
        item.mark = try await target.copyMark(folder)
        try await replace(marked, with: item)
      }
      guard let mark = item.mark else { throw MailboxFailure.invalidated }
      if uid == nil {
        uid = try await target.appendCopy(bytes, to: folder, of: item.message, mark: mark)
        if uid == nil { uid = try await target.findCopy(folder, messageID: messageID, mark: mark) }
      }
    } catch TransferFailure.renumbered {
      let renumbered = item
      item.blocked = true
      return try await replace(renumbered, with: item)
    } catch IMAPFailure.missingFolder, IMAPFailure.rejected {
      // A definite refusal: the server took nothing, and the source stays where it was.
      return try await refuse(item)
    }
    guard let uid else { throw MailboxFailure.unavailable }
    try await update { state in
      guard let index = state.transfers?.firstIndex(of: item) else {
        throw MailboxFailure.invalidated
      }
      state.transfers?.remove(at: index)
      let message = state.messages.first(where: item.message.identifies) ?? item.message
      try state.validate(message)
      state.pending =
        (state.pending ?? []) + [
          Pending(id: UUID(), owner: owner, message: message, action: .init(GmailAction.trash))
        ]
    }
    moved[item.id] = (item, uid)
    refusalOrigins[item.id] = nil
  }

  // Exactly one Message-ID that an IMAP search can carry; otherwise no copy can be proven ours.
  static func transferID(_ bytes: Data) -> String? {
    guard let raw = (try? MIMEMessage(bytes: bytes))?.headers.messageId,
      let id = MIMEHeaders.unfolded(raw)?.trimmingCharacters(in: .whitespaces), isMessageID(id)
    else { return nil }
    let bare = String(id.dropFirst().dropLast())
    guard
      bare.range(of: #"^[^\s\p{Cc}<>"\\@]+@[^\s\p{Cc}<>"\\@]+$"#, options: .regularExpression)
        != nil, bare.count <= 300
    else { return nil }
    return bare
  }
}
