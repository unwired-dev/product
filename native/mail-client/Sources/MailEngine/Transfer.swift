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

  // The destination before the first copy, so a copy it already held, such as the same message
  // delivered to both accounts, is never taken for this move's. In an IMAP folder only a copy at
  // or above `uidNext` is ours, in Gmail only a message added after `history`, and in a Microsoft
  // folder only a message `held` does not name. `held` names the copies in every Microsoft folder,
  // because a Mail Rule can move one between the Inbox and the destination. An older app's mark names
  // only those in the destination and lacks `everywhere`. For an IMAP Inbox, `folders` names those that
  // a Mail Rule could then move the copy to, and `others` the rest. For another IMAP folder, `inbox`
  // names the copies in the Inbox, which a Mail Rule could move there.
  struct Mark: Codable, Equatable, Sendable {
    var uidValidity, uidNext: UInt32?
    var history: String?
    var held: [String]?
    var folders, others: [String]?
    var inbox: IMAPReader.Matches?
    var everywhere: Bool?

    var valid: Bool {
      switch (uidValidity, uidNext, history, held) {
      case (let validity?, let next?, nil, nil): validity > 0 && next > 0
      case (nil, nil, let history?, nil): UInt64(history) != nil
      case (nil, nil, nil, let held?): held.count < 10 && held.allSatisfy(GraphReader.valid)
      default: false
      }
    }
  }

  // The copy this move made: its UID in the IMAP folder, or the Gmail or Microsoft message.
  enum Copy: Equatable, Sendable {
    case uid(UInt32)
    case gmail(GmailReader.Copy)
    case graph(String)
  }

  // A completed move, until its Undo is used or replaced. `trash` names the source's Trash change.
  struct Moved: Sendable {
    let transfer: Transfer
    let copy: Copy
    let trash: UUID
    var restored = false
  }

  let id: UUID
  let owner: MailboxOwner
  var message: InboxMessage
  let destination: Destination
  var mark: Mark?
  var attempts = 0
  var blocked: Bool?

  var isBlocked: Bool { blocked == true || attempts >= 5 }

  var valid: Bool {
    attempts >= 0 && !destination.folder.isEmpty && destination.account == owner.account
      && destination.profile == owner.profile && destination.connection != owner.connection
      && mark?.valid != false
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

  /// The other workers of the Product Account, whose mailboxes share the limit of saved bodies.
  func others(than worker: MailboxWorker) -> [MailboxWorker] {
    entries.withLock { entries in
      entries.filter { $0.key[0] == worker.scope.account.id }.values.joined()
        .compactMap(\.worker).filter { $0 !== worker }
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

// `renumbered`: nothing can prove whether an earlier copy landed. `refused`: a definite refusal.
private enum TransferFailure: Error { case renumbered, refused }

// The destination side: an IMAP connection takes a byte-for-byte APPEND, Gmail and Microsoft an
// import of the same bytes.
extension MailboxWorker {
  nonisolated var isGmail: Bool { graph == nil && imap == nil && mailbox is any GmailTransport }
  nonisolated var takesCopies: Bool { imap != nil || graph != nil || isGmail }

  // The same Product Account, connection generation and Profile the move was queued for.
  nonisolated func receives(_ destination: Transfer.Destination) -> Bool {
    takesCopies && scope.account.id == destination.account
      && scope.connection.id == destination.connection
      && scope.connection.epoch == destination.epoch && owner.profile == destination.profile
  }

  // Graph's request limit for one message's MIME, as for sendMail.
  static let graphImportLimit = 3_000_000

  // Folders a moved message can go to, by ID and name: the Inbox and user folders or labels of
  // Gmail and of a Microsoft account granted the import, or the selectable folders of an IMAP
  // server whose Undo can move the copy to a trustworthy Trash. Drafts, All Mail and Trash are
  // left out.
  // Undo trashes a copy already made, which needs no import grant.
  func copyFolders(importing: Bool = true, locally: Bool = false) async -> [GmailLabel] {
    // A connection no window has opened reads its saved folders.
    var saved = published
    if saved == nil { saved = try? await read(displayOnly: true, locally: locally).1 }
    guard let imap else {
      guard takesCopies, let labels = saved?.labels else { return [] }
      if importing, let graph, await !graph.transport.importsMIME() { return [] }
      return [GmailLabel(id: "INBOX", name: "INBOX")] + labels
    }
    guard let state = saved?.imap, state.capabilities?.moves == true else { return [] }
    // A Trash chosen at setup counts as Trash even without its LIST attribute.
    let folders = state.folders.resolving(imap.transport.imapChoices)
    guard folders.unique("trash") != nil else { return [] }
    return folders.filter {
      $0.selectable && Set($0.roles).isDisjoint(with: ["drafts", "all", "trash"])
    }.map { GmailLabel(id: $0.name, name: $0.name) }
  }

  // Undo can still move a copy out of this folder into Trash.
  func trashes(_ folder: String, locally: Bool = false) async -> Bool {
    await copyFolders(importing: false, locally: locally).contains {
      $0.id.utf8.elementsEqual(folder.utf8)
    }
  }

  func copyMark(_ folder: String, messageID: String) async throws -> Transfer.Mark {
    if let graph {
      // A folder Microsoft no longer has is a definite refusal.
      guard try await graph.copies(messageID, in: folder) != nil,
        let held = try await graph.copies(messageID, in: nil)
      else { throw TransferFailure.refused }
      return .init(held: held, everywhere: true)
    }
    guard let imap else {
      // Gmail may merge an import with a message it already holds under the same Message-ID, and
      // a search must be able to name it, so either refuses the move before anything is copied.
      return try await gmailRead { reader in
        let labels = folder == "INBOX" ? [] : try await reader.labels().map(\.id)
        guard Self.gmailSearchable(messageID), folder == "INBOX" || labels.contains(folder) else {
          throw TransferFailure.refused
        }
        let history = try await reader.profile().historyId
        guard try await !reader.holds(messageID) else { throw TransferFailure.refused }
        return .init(history: history)
      }
    }
    let (inbox, selection, listed) = try await imap.session {
      session -> (IMAPReader.Matches?, IMAPReader.Selection, [IMAPState.Folder]?) in
      // A folder the server no longer lists is a definite refusal, not a retry.
      let listing = try await session.listing()
      guard
        listing.folders.contains(where: {
          $0.selectable && $0.name.utf8.elementsEqual(folder.utf8)
        })
      else { throw IMAPFailure.missingFolder }
      // A rule could also use a folder that the server did not list.
      let all = folder == "INBOX" && listing.skippable.isEmpty
      // The Inbox comes first, so that a message which a rule moves meanwhile is named.
      let inbox: IMAPReader.Matches? =
        folder == "INBOX" ? nil : try await session.read(.sent("INBOX", messageID: messageID))
      try inbox?.validate(limit: 2)
      return try await (
        inbox, session.read(.examine(folder)), all ? listing.folders : nil
      )
    }
    guard selection.uidValidity > 0, selection.uidNext > 0 else {
      throw MailboxFailure.unavailable
    }
    return .init(
      uidValidity: selection.uidValidity, uidNext: selection.uidNext,
      folders: listed?.filter(\.holdsCopies).map(\.name),
      others: listed?.filter { !$0.holdsCopies }.map(\.name), inbox: inbox)
  }

  // Our copy is a Message-ID match the mark does not account for. A renumbered folder or lost
  // Gmail history proves nothing.
  func findCopy(_ folder: String, messageID: String, mark: Transfer.Mark) async throws
    -> Transfer.Copy?
  {
    if let graph {
      guard let held = mark.held else { throw TransferFailure.renumbered }
      let inbox = folder == "INBOX"
      guard let found = try await graph.copies(messageID, in: inbox ? nil : folder) else {
        throw MailboxFailure.unavailable
      }
      let ours = found.filter { !held.contains($0) }
      guard ours.count <= 1 else { throw TransferFailure.renumbered }
      guard let copy = ours.first else { return nil }
      // Else the Inbox can have held this one, and a rule moved it here.
      guard inbox || mark.everywhere == true else { throw TransferFailure.renumbered }
      // A Mail Rule of another device can move the copy out of the Inbox. Nothing links it to the
      // import there, so the person decides, instead of a second copy or the loss of the source.
      if inbox, try await graph.copies(messageID, in: folder)?.contains(copy) != true {
        throw TransferFailure.renumbered
      }
      return .graph(copy)
    }
    guard let imap else {
      guard let history = mark.history,
        let copies = try await gmailRead({
          try await $0.added(after: history, messageID: messageID)
        }),
        copies.count <= 1
      else { throw TransferFailure.renumbered }
      return copies.first.map(Transfer.Copy.gmail)
    }
    guard let uidValidity = mark.uidValidity, let uidNext = mark.uidNext else {
      throw TransferFailure.renumbered
    }
    // A refused search proves nothing about an earlier APPEND: leave the move unresolved.
    let matches: IMAPReader.Matches
    let inbox: IMAPReader.Selection?
    do {
      (matches, inbox) = try await imap.session {
        try await (
          $0.read(.sent(folder, messageID: messageID)),
          folder == "INBOX" ? $0.read(.examine(folder)) : nil
        )
      }
    } catch IMAPFailure.rejected, IMAPFailure.missingFolder {
      throw MailboxFailure.unavailable
    }
    try matches.validate(limit: 2)
    guard matches.uidValidity == uidValidity else { throw TransferFailure.renumbered }
    let ours = matches.uids.filter { $0 >= uidNext }
    guard ours.count <= 1 else { throw TransferFailure.renumbered }
    if let inbox {
      // The server can renumber the Inbox after the search, whose UID then names another message.
      guard inbox.uidValidity == uidValidity else { throw TransferFailure.renumbered }
      guard !ours.isEmpty else {
        // A rule can have taken the copy out since. Only if nothing came into the Inbox, by its next
        // UID after the search, was no copy made.
        guard inbox.uidNext == uidNext else { throw TransferFailure.renumbered }
        return nil
      }
      // Another move can have brought the one in the Inbox, after a rule took this move's copy out.
      // Even a confirmed APPEND proves no more when the server does not name its UID.
      if try await mayHoldElsewhere(messageID, mark, imap) { throw TransferFailure.renumbered }
    } else if !ours.isEmpty, mark.inbox?.total != 0 {
      // A rule can have moved one that the Inbox held here, unless the Inbox still has them all. A
      // search names only the newest two, and a mark from before Mail Rules none.
      guard let held = mark.inbox else { throw TransferFailure.renumbered }
      let left: IMAPReader.Matches
      do {
        left = try await imap.session { try await $0.read(.sent("INBOX", messageID: messageID)) }
      } catch IMAPFailure.rejected, IMAPFailure.missingFolder {
        throw MailboxFailure.unavailable
      }
      try left.validate(limit: 2)
      guard left.uidValidity == held.uidValidity, held.uids.count == held.total,
        Set(held.uids).isSubset(of: left.uids)
      else { throw TransferFailure.renumbered }
    }
    return ours.first.map(Transfer.Copy.uid)
  }

  // As for Microsoft's Inbox. This searches every folder that a rule can use. The copy can also be
  // in one that the server did not list, or in one that a rule could use before it went or became
  // Sent, Drafts or All Mail. So the folders must still be those of the mark. A mark from before
  // Mail Rules, or from a list that was not complete, does not tell.
  private func mayHoldElsewhere(
    _ messageID: String, _ mark: Transfer.Mark, _ imap: IMAPReader
  ) async throws -> Bool {
    guard let usable = mark.folders, let others = mark.others else { return true }
    func names(_ folders: [String]) -> Set<Data> { Set(folders.map { Data($0.utf8) }) }
    return try await imap.session { session in
      let listing = try await session.listing()
      let folders = listing.folders.filter(\.holdsCopies)
      guard names(folders.map(\.name)) == names(usable),
        names(listing.folders.filter { !$0.holdsCopies }.map(\.name)) == names(others)
      else { return true }
      for folder in folders where folder.name != "INBOX" {
        do {
          let found: IMAPReader.Matches = try await session.read(
            .sent(folder.name, messageID: messageID))
          if found.total > 0 { return true }
        } catch IMAPFailure.rejected, IMAPFailure.missingFolder {
          // As above, a refused search proves nothing.
          throw MailboxFailure.unavailable
        }
      }
      return !listing.skippable.isEmpty
    }
  }

  // The read state, star and received date come along where the destination keeps them; labels
  // and the Thread stay behind.
  func appendCopy(
    _ bytes: Data, to folder: String, of message: InboxMessage, messageID: String,
    mark: Transfer.Mark
  ) async throws -> Transfer.Copy? {
    if let graph {
      guard bytes.count <= Self.graphImportLimit,
        let id = try await graph.importCopy(bytes, into: folder)
      else { throw TransferFailure.refused }
      return .graph(id)
    }
    guard let imap else {
      let labels =
        [folder] + (message.unread ? ["UNREAD"] : [])
        + (message.labels.contains("STARRED") ? ["STARRED"] : [])
      guard let copy = try await gmailRead({ try await $0.importCopy(bytes, labels: labels) })
      else {
        throw TransferFailure.refused
      }
      // Gmail may merge an import with a message it already held that its search missed, and
      // name that one, so the reply counts only as a message added after the mark.
      guard let history = mark.history,
        try await gmailRead({ try await $0.added(after: history, messageID: messageID) })?
          .contains(copy) == true
      else { throw TransferFailure.renumbered }
      return .gmail(copy)
    }
    guard let uidValidity = mark.uidValidity, let uidNext = mark.uidNext else {
      throw TransferFailure.renumbered
    }
    var flags = [IMAPRequest.Flag]()
    if !message.unread { flags.append(.seen) }
    if message.labels.contains("STARRED") { flags.append(.flagged) }
    let date = Self.instant(message.receivedAt)
    struct Receipt: Decodable { let uid, uidValidity: UInt32? }
    let reply: Receipt = try await imap.session {
      try await $0.read(.append(folder, message: bytes, flags: flags, date: date))
    }
    guard let uid = reply.uid, reply.uidValidity == uidValidity, uid >= uidNext else {
      return nil
    }
    return .uid(uid)
  }

  // Microsoft imports a message unread; a read source makes its copy read too. It repeats safely.
  func settleCopy(_ copy: Transfer.Copy, of message: InboxMessage) async throws {
    guard case .graph(let id) = copy, let graph, !message.unread else { return }
    guard try await graph.request(.readState(message: id, read: true)).status == 200 else {
      throw MailboxFailure.unavailable
    }
  }

  // Undo queues only the copy this move made, by its UID or provider ID, for this connection's
  // Trash. It takes the copy as the destination lists it, so the change names the row a refresh
  // caches. A copy that is gone, or has left the folder, needs nothing.
  func trashCopy(
    _ made: Transfer.Copy, of transfer: Transfer, report: (@Sendable (MailboxScope) -> Void)? = nil
  ) async throws {
    let folder = transfer.destination.folder
    let id = UUID()
    let origin = report.map { report in
      RefusalOrigin(subscription: nil, report: { [scope] in report(scope) }, ignoresGone: true)
    }
    if case .uid(let uid) = made {
      guard let uidValidity = transfer.mark?.uidValidity, imap != nil else {
        throw MailboxFailure.invalidated
      }
      let message = transfer.message
      let copy = IMAPState.Message(
        id: "\(uidValidity).\(uid).\(folder)", folder: folder, uidValidity: uidValidity,
        uid: uid, sender: message.sender, address: message.address, subject: message.subject,
        preview: message.preview, receivedAt: message.receivedAt, unread: message.unread)
      try await changeIMAP { state in
        try state.enqueue(
          .trash, id: id, message: copy, owner: owner,
          choices: imap?.transport.imapChoices ?? [:])
      }
      changeOrigins[id] = origin
      return
    }
    let state = try await read().1
    func cached(_ id: String) -> InboxMessage? {
      state.messages.first { $0.id == id }
        ?? state.views?.lazy.compactMap { $0.messages.first { $0.id == id } }.first
    }
    let message: InboxMessage?
    switch made {
    case .gmail(let copy):
      guard isGmail else { throw MailboxFailure.invalidated }
      if let row = cached(copy.id) {
        message = row
      } else {
        message = try await gmailRead { try await $0.message(copy.id) }
      }
      guard message.map({ $0.thread == copy.thread }) != false else {
        throw MailboxFailure.invalidated
      }
    case .graph(let id):
      guard let graph else { throw MailboxFailure.invalidated }
      if roles.isEmpty { roles = try await graph.discover() }
      if let row = cached(id) {
        message = row
      } else {
        message = try await graph.changed([id], view: folder, roles: roles).rows.first
      }
    case .uid: throw MailboxFailure.invalidated
    }
    guard let message else { return }
    try await update { state in
      try state.validate(message)
      state.pending =
        (state.pending ?? []) + [
          Pending(id: id, owner: owner, message: message, action: .init(GmailAction.trash))
        ]
    }
    changeOrigins[id] = origin
  }

  // A Message-ID that a Gmail search names exactly.
  static func gmailSearchable(_ id: String) -> Bool {
    id.wholeMatch(of: #/[A-Za-z0-9._%+=-]+@[A-Za-z0-9._%+=-]+/#) != nil
  }
}

// The source side: Gmail and Microsoft serve a message's original bytes, and IMAP its source.
extension MailboxWorker {
  public nonisolated var readsSource: Bool {
    imap != nil ? mailbox is any IMAPBodyStore : mailbox is any GmailSource
  }

  // Reads its messages' bytes and, once a copy is made, can move the source to its own Trash.
  func sendsCopies() -> Bool { readsSource && moves(published?.imap).trash }

  /// A move to another connection cannot queue behind the message's own change, so that is sent
  /// first. If it stays unsent, the move fails after that one attempt.
  func sendChange(to row: Row) async throws {
    func waits() async throws -> Bool {
      let state = try await read().1
      return state.pending?.contains { $0.message.id == row.message.id } == true
        || state.imap?.pending?.contains { $0.message.id == row.message.id } == true
    }
    guard try await waits() else { return }
    do { try await reconnect() } catch let error where !Self.ends(error) {
      do { guard try await waits() else { return } } catch let failure where Self.ends(failure) {
        throw failure
      } catch {}
      // These would have the window run the move again, as they do when only its list was old.
      guard let failure = error as? MailboxFailure, [.invalidated, .conflict].contains(failure)
      else { throw error }
      throw MailboxFailure.unavailable
    }
  }

  public func transfer(
    _ row: Row, in inbox: Inbox, to target: MailboxWorker, folder: String,
    report: (@Sendable () -> Void)? = nil
  ) async throws -> UUID {
    let folders = await target.copyFolders()
    // Once the copy is made, the source must be able to go to its own Trash.
    guard readsSource, target.takesCopies, target.scope.account == scope.account,
      target.scope.connection.id != scope.connection.id, target.owner.profile == owner.profile,
      (target.scope.profile ?? owner.profile) == owner.profile,
      folders.contains(where: { $0.id.utf8.elementsEqual(folder.utf8) }), !row.message.isDraft,
      sendsCopies()
    else { throw MailboxFailure.invalidated }
    try validate(row, in: inbox)
    let destination = Transfer.Destination(
      account: target.scope.account.id, profile: owner.profile, folder: folder,
      connection: target.scope.connection.id, epoch: target.scope.connection.epoch)
    let id = UUID()
    // A refusal reaches the window that asked, even after the move returned.
    transferOrigins[id] = .init(subscription: inbox.id, report: report)
    do {
      try await update(expectedRevision: row.searchRevision) { state in
        // Search and history rows of a message still in the Inbox resolve as well as cached ones.
        guard let message = row.current(in: state),
          message.inView("INBOX"), !message.isDraft,
          state.pending?.contains(where: { $0.message.id == message.id }) != true,
          state.imap?.pending?.contains(where: { $0.message.id == message.id }) != true
        else { throw MailboxFailure.invalidated }
        let item = Transfer(id: id, owner: owner, message: message, destination: destination)
        guard item.valid else { throw MailboxFailure.invalidated }
        state.transfers = (state.transfers ?? []) + [item]
      }
    } catch {
      transferOrigins[id] = nil
      throw error
    }
    return id
  }

  // Before a copy could have been sent, Undo drops the move. After the copy, it restores the
  // source from Trash and queues our copy for the destination's Trash. Nothing is expunged.
  func permitsTransferUndo(_ id: UUID) async throws -> Bool {
    if let done = moved[id] {
      guard let target = TransferPeers.shared.worker(done.transfer.destination),
        target.receives(done.transfer.destination)
      else { return false }
      if imap != nil, !done.restored,
        try await readable(locally: true)?.1.imap?
          .permits(done.trash, original: done.transfer.message) != true
      {
        return false
      }
      return await target.trashes(done.transfer.destination.folder, locally: true)
    }
    return try await readable(locally: true)?.1.transfers?
      .contains { $0.id == id && $0.mark == nil } == true
  }

  /// Returns the mailboxes that now have a change to send. `report` hears which of them permanently
  /// refused its change.
  @discardableResult func undoTransfer(
    _ id: UUID, report: (@Sendable (MailboxScope) -> Void)? = nil
  ) async throws -> [MailboxWorker] {
    guard var done = moved[id] else {
      try await update { state in
        guard let index = state.transfers?.firstIndex(where: { $0.id == id && $0.mark == nil })
        else { throw MailboxFailure.invalidated }
        state.transfers?.remove(at: index)
      }
      transferOrigins[id] = nil
      return []
    }
    let transfer = done.transfer
    guard let target = TransferPeers.shared.worker(transfer.destination),
      target.receives(transfer.destination), await target.trashes(transfer.destination.folder)
    else { throw MailboxFailure.unavailable }
    if !done.restored {
      let restore: UUID? = try await update { state in
        if var current = state.imap {
          let id = try current.undo(
            done.trash, original: transfer.message, owner: owner, spam: false, notSpam: false)
          state = current.snapshot()
          return id
        }
        try state.validate(transfer.message)
        let id = UUID()
        state.pending =
          (state.pending ?? []) + [
            Pending(
              id: id, owner: owner, message: transfer.message,
              action: .init(kind: .restore, add: ["INBOX"], remove: ["TRASH"]))
          ]
        return id
      }
      if let restore, let report {
        changeOrigins[restore] = .init(subscription: nil, report: { [scope] in report(scope) })
      }
      // A failure below leaves the Undo available, and it then only trashes the copy.
      done.restored = true
      moved[id] = done
    }
    try await target.trashCopy(done.copy, of: transfer, report: report)
    moved[id] = nil
    return [self, target]
  }

  // Keep the stop marker through the attempt. A failed manual retry, even before
  // the first network call, must still be immediately discardable.
  func recoverTransfer(_ item: Transfer, _ action: Recovery) async throws {
    if action == .discard {
      try await replace(item, with: nil)
      transferOrigins[item.id] = nil
      try? await TransferPeers.shared.worker(item.destination)?.endImport(item.id)
      return
    }
    guard readsSource, let target = TransferPeers.shared.worker(item.destination) else {
      throw MailboxFailure.unavailable
    }
    try await run(item, into: target, manual: true)
    if moved[item.id] != nil { await target.received(in: [item.destination.folder]) }
    if try await readAgain().1.transfers?.contains(where: { $0.id == item.id }) == true {
      throw MailboxFailure.unavailable
    }
  }

  func dispatchTransfers() async throws {
    guard readsSource else { return }
    // Each destination reads its folders once, also when a later move fails.
    var received = [MailboxScope: (target: MailboxWorker, folders: Set<String>)]()
    defer {
      for (target, folders) in received.values { Task { await target.received(in: folders) } }
    }
    for item in try await readAgain().1.transfers ?? [] where !item.isBlocked {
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
        if moved[item.id] != nil {
          received[target.scope, default: (target, [])].folders.insert(item.destination.folder)
        }
      } catch let failure as MailboxFailure where [.deviceRevoked, .cancelled].contains(failure) {
        throw failure
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // An attempt that began is recorded. The next reconnect reconciles before any new copy.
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

  private func refuse(_ item: Transfer, by target: MailboxWorker) async throws {
    try? await target.endImport(item.id)
    try await update(rejection: item.id) { state in
      guard let index = state.transfers?.firstIndex(of: item) else {
        throw MailboxFailure.invalidated
      }
      state.transfers?.remove(at: index)
    }
  }

  /// The Raw Message Source, for the person to inspect. It needs no window, so it can be read
  /// again after the message leaves the list.
  public func source(of message: InboxMessage) async throws -> Data {
    try await BodyReads.shared.load(scope) {
      try await self.sourceBytes(message)
    }
  }

  /// Yields when this device loses the account, whatever found that out. At once if it already has.
  @MainActor public func revocations() -> AsyncStream<Void> {
    (mailbox as? any RevocationSource)?.revocations() ?? AsyncStream { $0.finish() }
  }

  // Each attempt reads the source again, through its own provider. The bytes stay in memory.
  private func sourceBytes(_ message: InboxMessage) async throws -> Data {
    guard imap != nil else {
      guard let source = mailbox as? any GmailSource else { throw MailboxFailure.invalidated }
      guard graph == nil else { return try await source.source(id: message.id) }
      return try await gmailRead { _ in try await source.source(id: message.id) }
    }
    guard let store = mailbox as? any IMAPBodyStore, let original = IMAPState.message(message)
    else { throw MailboxFailure.invalidated }
    let id = IMAPMessageID(
      scope: scope, folder: original.folder, uidValidity: original.uidValidity, uid: original.uid)
    return try await store.source().read(id).bytes
  }

  private func run(_ transfer: Transfer, into target: MailboxWorker, manual: Bool = false)
    async throws
  {
    let destination = transfer.destination
    guard target.receives(destination) else { return try await refuse(transfer, by: target) }
    // Neither side's wait after Gmail's usage limit costs the move an attempt.
    try checkGmailLimit(automatic: !manual)
    try await target.checkGmailLimit(automatic: !manual)
    var item = transfer
    item.attempts += 1
    try await replace(transfer, with: item)
    let bytes = try await sourceBytes(item.message)
    guard let messageID = Self.transferID(bytes) else {
      return try await refuse(item, by: target)
    }
    let folder = destination.folder
    // Not every provider's list tells this, and the destination may.
    var message = item.message
    message.severalSenders = Self.namesSeveralSenders(bytes)
    var copy: Transfer.Copy?
    do {
      if let mark = item.mark {
        copy = try await target.findCopy(folder, messageID: messageID, mark: mark)
      } else {
        let marked = item
        item.mark = try await target.copyMark(folder, messageID: messageID)
        try await replace(marked, with: item)
      }
      guard let mark = item.mark else { throw MailboxFailure.invalidated }
      if copy == nil {
        if folder == "INBOX" {
          try await target.expectImport(item.id, of: message, messageID: messageID)
        }
        copy = try await target.appendCopy(
          bytes, to: folder, of: item.message, messageID: messageID, mark: mark)
        if copy == nil {
          copy = try await target.findCopy(folder, messageID: messageID, mark: mark)
        }
      }
    } catch TransferFailure.renumbered {
      let renumbered = item
      item.blocked = true
      return try await replace(renumbered, with: item)
    } catch IMAPFailure.missingFolder, IMAPFailure.rejected, TransferFailure.refused {
      // A definite refusal: the destination took nothing, and the source stays where it was.
      return try await refuse(item, by: target)
    }
    guard let copy, let mark = item.mark else { throw MailboxFailure.unavailable }
    try await target.settleCopy(copy, of: item.message)
    try await target.settleImport(
      item.id, copy, of: message, messageID: messageID, mark: mark, in: folder)
    let trash = UUID()
    try await update { state in
      guard let index = state.transfers?.firstIndex(of: item) else {
        throw MailboxFailure.invalidated
      }
      state.transfers?.remove(at: index)
      if var current = state.imap {
        guard
          let original = current.cache(item.message.imapFolder)?.messages.first(where: {
            $0.id == item.message.id
          }) ?? IMAPState.message(item.message)
        else { throw MailboxFailure.invalidated }
        try current.enqueue(
          .trash, id: trash, message: original, owner: owner,
          choices: imap?.transport.imapChoices ?? [:])
        current.transfers = state.transfers
        state = current.snapshot()
        return
      }
      let message = state.messages.first(where: item.message.identifies) ?? item.message
      try state.validate(message)
      state.pending =
        (state.pending ?? []) + [
          Pending(id: trash, owner: owner, message: message, action: .init(GmailAction.trash))
        ]
    }
    moved[item.id] = .init(transfer: item, copy: copy, trash: trash)
    // The source can still refuse its Trash, which ends the move's Undo.
    var origin = transferOrigins.removeValue(forKey: item.id)
    origin?.ignoresGone = true
    changeOrigins[trash] = origin
  }

  private static func namesSeveralSenders(_ bytes: Data) -> Bool {
    // Nil when the message repeats the field.
    (try? MIMEMessage(bytes: bytes))?.headers.from.map(GmailReader.namesSeveral) ?? true
  }

  // Exactly one Message-ID that a provider search can carry; otherwise no copy can be proven ours.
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

extension IMAPState {
  static func place(of id: String) -> (validity: UInt32, uid: UInt32, folder: String)? {
    // By scalars: a folder's name can begin with one that combines with the dot before it.
    let parts = id.unicodeScalars.split(separator: ".", maxSplits: 2).map { String($0) }
    guard parts.count == 3, let validity = UInt32(parts[0]), let uid = UInt32(parts[1]) else {
      return nil
    }
    return (validity, uid, parts[2])
  }

  // The IMAP message an Inbox row names: its ID is UIDVALIDITY, UID and folder.
  static func message(_ row: InboxMessage) -> Message? {
    guard let place = place(of: row.id) else { return nil }
    let message = Message(
      id: row.id, folder: place.folder, uidValidity: place.validity, uid: place.uid,
      sender: row.sender,
      address: row.address, subject: row.subject, preview: row.preview,
      receivedAt: row.receivedAt, unread: row.unread)
    return message.valid ? message : nil
  }
}

// Microsoft as a destination. Graph's import is a beta API that only the vault calls.
extension GraphReader {
  // The messages with the Message-ID in this folder, or in all if it is nil, at most nine. Nil when
  // the folder is gone.
  func copies(_ messageID: String, in folder: String?) async throws -> [String]? {
    let quoted = "internetMessageId eq '<\(messageID.replacing("'", with: "''"))>'"
    guard let filter = quoted.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
      throw MailboxFailure.unavailable
    }
    let reply = try await request(
      .read(
        Self.root + (folder.map { Self.path($0) + "/" } ?? "")
          + "messages?$select=id&$top=10&$filter=" + filter))
    if reply.status == 404 { return nil }
    let page: Page<ID> = try decode(reply)
    guard page.next == nil, page.value.count < 10, page.value.allSatisfy({ Self.valid($0.id) })
    else { throw MailboxFailure.unavailable }
    return page.value.map(\.id)
  }

  // Nil is a definite refusal: Microsoft imported nothing.
  func importCopy(_ bytes: Data, into folder: String) async throws -> String? {
    let reply = try await request(
      .importMIME(folder: Self.roles[folder] ?? folder, message: bytes))
    if [400, 404, 413].contains(reply.status) { return nil }
    let value: ID = try decode(reply, status: 201)
    guard Self.valid(value.id) else { throw MailboxFailure.unavailable }
    return value.id
  }
}
