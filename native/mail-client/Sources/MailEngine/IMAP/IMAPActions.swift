import Foundation
import MailDomain

extension IMAPState {
  struct Copy: Codable, Equatable {
    let uidValidity, uid: UInt32
  }

  // A refused source deletion leaves a verified copy, but no pending user action.
  struct PartialCopy: Codable {
    let owner: MailboxOwner
    let from, destination: String
    let copied: Copy

    func matches(_ owner: MailboxOwner, source: String, target: String) -> Bool {
      self.owner == owner && from.utf8.elementsEqual(source.utf8)
        && destination.utf8.elementsEqual(target.utf8)
    }
  }

  struct Action: Codable, Equatable {
    let kind: Pending.Change.Kind
    let destination: String?

    var role: String? {
      switch kind {
      case .archive: "archive"
      case .trash: "trash"
      case .spam: "junk"
      default: nil
      }
    }

    var flag: IMAPRequest.Flag? {
      switch kind {
      case .read, .unread: .seen
      case .star, .unstar: .flagged
      default: nil
      }
    }

    var set: Bool { kind == .read || kind == .star }

    func apply(to message: inout Message) {
      if flag == .seen { message.unread = !set }
      if flag == .flagged { message.flagged = set }
    }
  }

  struct Intent: Codable, Equatable {
    let id: String
    let action: Action
    let message: Message
    var attempts: Int
    var quiet, undoing: Bool?
    // As for Gmail's queued changes.
    var claimed: Bool?
    var claims: [UUID]?
    // Refuses the move if the message has become a Draft. Saved under its first use's name.
    var spamUndo: Bool?
    // The role, junk or trash, that a restore's source must still have, or the
    // destination of Not Spam's Undo.
    var folderRole: String?
    var copied: Copy?
    var owner: MailboxOwner?
    // As for Gmail's queued changes.
    var rule: RuleRun.Origin?

    var silent: Bool { quiet == true || claimed == true }
    var blocked: Bool { action.destination != nil && attempts > 0 && copied == nil }
    /// Whether both set the same flag of the same message.
    func repeats(_ item: Self) -> Bool {
      message.id == item.message.id && action.flag != nil && action.flag == item.action.flag
    }
    var valid: Bool {
      guard message.valid, !id.isEmpty, attempts >= 0 else { return false }
      if action.flag != nil { return action.destination == nil && copied == nil }
      guard action.role != nil || [.move, .restore].contains(action.kind),
        let destination = action.destination, !destination.isEmpty, destination != message.folder
      else { return false }
      return copied.map { $0.uid > 0 && $0.uidValidity > 0 && attempts > 0 } ?? true
    }
  }

  private func canMove(to destination: String) -> Bool {
    capabilities?.moves == true
      && folders.contains { $0.selectable && $0.name.utf8.elementsEqual(destination.utf8) }
  }

  mutating func enqueue(
    _ action: GmailAction, id: UUID, message: Message, owner: MailboxOwner,
    choices: [String: String] = [:], protectingDraft: Bool = false, folderRole: String? = nil,
    quiet: Bool = false, rule: RuleRun.Origin? = nil
  ) throws {
    let kind = Pending.Change(action).kind
    if (kind == .spam || protectingDraft)
      && (message.draft == true || folders.isDrafts(message.folder))
    {
      throw MailboxFailure.invalidated
    }
    let role = Action(kind: kind, destination: nil).role
    let destination: String?
    switch action {
    case .move(let to, let from):
      guard from == message.folder else { throw MailboxFailure.invalidated }
      destination = to
    case .restore: destination = "INBOX"
    default: destination = role.flatMap(folders.resolving(choices).unique)
    }
    var item = Intent(
      id: id.uuidString, action: .init(kind: kind, destination: destination),
      message: message, attempts: 0, quiet: quiet ? true : nil,
      spamUndo: protectingDraft ? true : nil, folderRole: folderRole,
      owner: owner, rule: rule)
    guard item.valid,
      pending?.contains(where: { $0.message.id == message.id && $0.action.destination != nil })
        != true
    else { throw MailboxFailure.invalidated }
    if let destination {
      guard canMove(to: destination) else { throw MailboxFailure.unavailable }
      if let partial = partialCopies?.first(where: {
        $0.matches(owner, source: message.id, target: destination)
      }) {
        item.copied = partial.copied
        item.attempts = 1
        guard item.valid else { throw MailboxFailure.unavailable }
      }
    }
    pending = (pending ?? []) + [item]
  }

  // An absent source leaves the window just like a moved message, but
  // supplies no evidence that a destination copy exists.
  struct Settlement {
    let item: Intent
    let absent: Bool
    let moved: Copy?
    // Refused because the message is now a Draft, which stays in its folder.
    var draft = false
    var departed: Bool { !draft && (absent || item.action.destination != nil) }
  }

  /// The server confirmed a copy of the first pending move. It is in its folder from now on, also
  /// when its source is never deleted or is found gone.
  mutating func copied(_ copy: Copy) {
    guard let item = pending?.first, let folder = item.action.destination else { return }
    pending?[0].copied = copy
    arrive(item.message, in: folder, as: "\(copy.uidValidity).\(copy.uid).\(folder)")
  }

  private mutating func arrive(_ message: Message, in folder: String, as id: String?) {
    var message = message
    // Only Sent keeps these.
    message.recipients = nil
    message.sentAt = nil
    if let id {
      arrivals?.removeAll { $0.id == id }
      relocations?.removeAll { $0.from == id }
    }
    arrivals = (arrivals ?? []) + [.init(folder: folder, message: message, id: id)]
    if folder == "INBOX" {
      var run = rules ?? RuleRun()
      run.handle([RuleRun.key(message)] + (id.map { [$0] } ?? []))
      rules = run
    }
  }

  mutating func finish(_ settlement: Settlement) {
    pending?.removeFirst()
    let item = settlement.item
    let id = item.message.id
    if settlement.departed { partialCopies?.removeAll { $0.from.utf8.elementsEqual(id.utf8) } }
    if settlement.departed { arrivals?.removeAll { $0.id == id } }
    if settlement.departed, !settlement.absent, let folder = item.action.destination {
      let target = settlement.moved.map { "\($0.uidValidity).\($0.uid).\(folder)" }
      relocations = (relocations ?? []) + [.init(from: id, to: target)]
      arrive(item.message, in: folder, as: target)
    }
    if settlement.departed {
      snoozedMail?.removeAll { $0.id == id }
      leavingMail?.removeAll { $0.id == id }
    }
    func settled(_ message: Message) -> Message {
      var message = message
      if settlement.draft { message.draft = true } else { item.action.apply(to: &message) }
      return message
    }
    snoozedMail = snoozedMail?.map { $0.id == id ? settled($0) : $0 }
    leavingMail = leavingMail?.map { $0.id == id ? settled($0) : $0 }
    arrivals = arrivals?.map { arrival in
      var arrival = arrival
      if arrival.id == id { arrival.message = settled(arrival.message) }
      return arrival
    }
    for i in mailboxes.indices {
      if settlement.absent && mailboxes[i].name == "INBOX" {
        mailboxes[i].cache.remember([item.message])
      }
      guard let j = mailboxes[i].cache.messages.firstIndex(where: { $0.id == id }) else { continue }
      if settlement.departed {
        mailboxes[i].cache.messages.remove(at: j)
      } else if settlement.draft {
        mailboxes[i].cache.messages[j].draft = true
      } else {
        item.action.apply(to: &mailboxes[i].cache.messages[j])
      }
    }
  }
}

extension IMAPReader {
  enum Outcome {
    case applied(IMAPState.Copy?), copied(IMAPState.Copy), refused, partial
    // The source is gone. `unsure` when a copy that the server confirmed can still be somewhere.
    case absent(unsure: Bool)
    // Refused because the message is now a Draft. `partial` when a verified copy remains.
    case draft(partial: Bool)
    // A rule's Mark as Read whose reply was lost: the message is read, by the rule or the person.
    case uncertain
    // A rule leaves the message: someone else read it, or marked it as unread after it was read.
    case left(read: Bool)
  }
  private struct Selected: Decodable { let uidValidity: UInt32 }
  private struct Receipt: Decodable {
    let uid, uidValidity: UInt32?
    let copied: Bool?
    var mapping: IMAPState.Copy? {
      guard let uid, let uidValidity, uid > 0, uidValidity > 0 else { return nil }
      return .init(uidValidity: uidValidity, uid: uid)
    }
  }
  private struct Empty: Decodable {}

  func recovered(_ item: IMAPState.Intent) async throws -> Outcome? {
    guard item.blocked else { return nil }
    let data = try await transport.imap(.receipt(item.id), session: nil)
    let reply = try JSONDecoder().decode(Receipt.self, from: data)
    guard let copied = reply.copied else { return nil }
    if !copied { return .applied(reply.mapping) }
    return reply.mapping.map(Outcome.copied)
  }

  // Only the server's receipt links these two UIDs. Matching subjects, Message-IDs
  // or a missing source cannot prove which copy belongs to an interrupted MOVE.
  func recheck(_ item: IMAPState.Intent) async throws -> Outcome {
    guard item.blocked, let destination = item.action.destination else {
      throw MailboxFailure.invalidated
    }
    return try await session { session in
      let source: Selected = try await session.read(.examine(item.message.folder))
      guard source.uidValidity == item.message.uidValidity else { throw MailboxFailure.unavailable }
      let target: Selected = try await session.read(.examine(destination))
      guard let outcome = try await recovered(item) else { throw MailboxFailure.unavailable }
      let mapping: IMAPState.Copy
      switch outcome {
      case .applied(let copy?), .copied(let copy): mapping = copy
      default: throw MailboxFailure.unavailable
      }
      guard target.uidValidity == mapping.uidValidity else { throw MailboxFailure.unavailable }
      let result: Flags = try await session.read(.flags([mapping.uid]))
      guard let target = result.flags.first(where: { $0.uid == mapping.uid }),
        !target.flags.contains(where: { $0.lowercased() == "\\deleted" })
      else {
        throw MailboxFailure.unavailable
      }
      return outcome
    }
  }

  /// Whether the copy that the server confirmed is still live in its folder. Nil proves neither,
  /// such as after the folder was renumbered.
  ///
  /// A folder that has no UIDVALIDITY or refuses the read fails like a lost connection. Only a
  /// deletion is worth another try then. Otherwise read the source next: that fails if the
  /// connection is lost.
  private func holds(
    _ copy: IMAPState.Copy, in folder: String, of folders: [IMAPState.Folder], deleting: Bool,
    _ session: Session
  ) async throws -> Bool? {
    guard folders.lists(folder) else { return nil }
    do {
      let target: Selected = try await session.read(.examine(folder))
      guard target.uidValidity == copy.uidValidity else { return nil }
      let reply: Flags = try await session.read(.flags([copy.uid]))
      guard let current = reply.flags.first(where: { $0.uid == copy.uid }) else { return false }
      return current.flags.contains { $0.lowercased() == "\\deleted" } ? nil : true
    } catch IMAPFailure.missingFolder {
      return nil
    } catch MailboxFailure.unavailable where !deleting {
      return nil
    }
  }

  // A STORE refusal need not block the rest of the queue. After COPY,
  // verify that no deletion is outstanding before allowing manual retry.
  func refusal(_ item: IMAPState.Intent) async throws -> Outcome {
    guard let copy = item.copied, let destination = item.action.destination else { return .refused }
    let source = item.message
    return try await session { session in
      var folders: [IMAPState.Folder] = []
      // Without a list the copy stays uncertain. A lost connection also fails the source read.
      do { folders = try await session.listing().folders } catch MailboxFailure.unavailable {}
      let live = try await holds(copy, in: destination, of: folders, deleting: false, session)
      let selected: Selected
      do { selected = try await session.read(.examine(source.folder)) } catch IMAPFailure
        .missingFolder
      { return .refused }
      guard selected.uidValidity > 0 else { throw MailboxFailure.unavailable }
      guard selected.uidValidity == source.uidValidity else { return .refused }
      let reply: Flags = try await session.read(.flags([source.uid]))
      guard let current = reply.flags.first(where: { $0.uid == source.uid }) else {
        return live == true ? .applied(copy) : .absent(unsure: live == nil)
      }
      if current.flags.contains(where: { $0.lowercased() == "\\deleted" }) {
        throw MailboxFailure.unavailable
      }
      return .partial
    }
  }

  // Commit a move attempt only once SELECT and LIST have confirmed its target.
  // Never replay it unless a durable COPYUID narrows the work to source deletion.
  func apply(_ item: IMAPState.Intent, prepare: @Sendable () async throws -> Void) async throws
    -> Outcome
  {
    if item.blocked {
      guard let reply = try await recovered(item) else { throw MailboxFailure.unavailable }
      return reply
    }
    return try await session { session in
      let message = item.message
      let capabilities = try await session.capabilities()
      func flags(_ uid: UInt32) async throws -> [String]? {
        let reply: Flags = try await session.read(.flags([uid]))
        return reply.flags.first { $0.uid == uid }?.flags
      }
      let protectDrafts = item.action.kind == .spam || item.spamUndo == true
      var destinationValid = true
      // Only `destinationValid` allows another deletion. A live copy proves the move by itself.
      var live: Bool?
      if let destination = item.action.destination {
        let listing = try await session.listing()
        let resolved = listing.folders.resolving(transport.imapChoices)
        destinationValid =
          listing.folders.lists(message.folder) && listing.folders.lists(destination)
          && (item.rule == nil
            || resolved.contains {
              $0.takesRules && $0.name.utf8.elementsEqual(destination.utf8)
            })
          && !(protectDrafts
            && (listing.folders.isDrafts(message.folder) || listing.folders.isDrafts(destination)))
          && (item.action.role.map {
            resolved.unique($0) == destination
          } ?? true)
          && (item.folderRole.map { role in
            let folder = item.action.kind == .restore ? message.folder : destination
            return resolved.contains {
              $0.name.utf8.elementsEqual(folder.utf8) && $0.removal == role
            }
          } ?? true)
        if let copy = item.copied {
          if !capabilities.contains("UIDPLUS") { destinationValid = false }
          live = try await holds(
            copy, in: destination, of: listing.folders, deleting: destinationValid, session)
          if live != true { destinationValid = false }
        } else if !destinationValid || capabilities.isDisjoint(with: ["MOVE", "UIDPLUS"]) {
          return .refused
        }
      }
      let selected: Selected = try await session.read(.select(message.folder))
      guard selected.uidValidity == message.uidValidity else { return .refused }
      guard let source = try await flags(message.uid) else {
        return live == true
          ? .applied(item.copied) : .absent(unsure: item.copied != nil && live == nil)
      }
      let draft = protectDrafts && source.contains { $0.lowercased() == "\\draft" }
      if draft {
        guard item.copied != nil else { return .draft(partial: false) }
        destinationValid = false
      }
      if !destinationValid {
        // STORE may have succeeded before UID EXPUNGE lost its reply. Keep the
        // COPYUID until resolved. Never remove another client's deletion flag.
        if source.contains(where: { $0.lowercased() == "\\deleted" }) {
          throw MailboxFailure.unavailable
        }
        if draft { return .draft(partial: live != false) }
        return live == false ? .refused : .partial
      }
      // Another app is deleting it.
      if item.rule != nil, source.contains(where: { $0.lowercased() == "\\deleted" }) {
        return .refused
      }
      // The person read it, unless an earlier Mark as Read lost its reply.
      if let rule = item.rule, rule.read == .no,
        source.contains(where: { $0.lowercased() == "\\seen" })
      {
        return item.action.kind == .read && item.attempts > 0 ? .uncertain : .left(read: true)
      }
      // Someone marked it as unread. Also after a lost reply, it was seen as read before.
      if [.yes, .maybe].contains(item.rule?.read), item.action.kind != .unread,
        !source.contains(where: { $0.lowercased() == "\\seen" })
      {
        return .left(read: false)
      }
      if let flag = item.action.flag {
        // After a lost reply, the rule's own mark then does not look like the person's.
        if item.rule != nil, item.action.kind == .read, item.attempts == 0 { try await prepare() }
        let _: Empty = try await session.read(.mark(message.uid, flag: flag, set: item.action.set))
        return .applied(nil)
      }
      guard let destination = item.action.destination else { return .refused }
      if let copy = item.copied {
        let _: Empty = try await session.read(.mark(message.uid, flag: .deleted, set: true))
        let _: Empty = try await session.read(.expunge(message.uid))
        // UID EXPUNGE can succeed after another client cleared the flag.
        guard let remaining = try await flags(message.uid) else { return .applied(copy) }
        if remaining.contains(where: { $0.lowercased() == "\\deleted" }) {
          throw MailboxFailure.unavailable
        }
        return .partial
      }
      if item.rule != nil && !capabilities.contains("MOVE") { return .refused }
      try await prepare()
      if capabilities.contains("MOVE") {
        let reply: Receipt = try await session.read(
          .move(message.uid, to: destination, intent: item.id))
        return .applied(reply.mapping)
      }
      let reply: Receipt = try await session.read(
        .copy(message.uid, to: destination, intent: item.id))
      guard let copy = reply.mapping else { throw MailboxFailure.unavailable }
      return .copied(copy)
    }
  }
}

extension [IMAPState.Folder] {
  /// Whether the name opens exactly this folder. One that is not listed, even for a moment, can open
  /// a folder of another namespace. INBOX is the same everywhere.
  fileprivate func lists(_ name: String) -> Bool {
    name == "INBOX" || contains { $0.selectable && $0.name.utf8.elementsEqual(name.utf8) }
  }
}

extension IMAPState {
  /// Whether the change has left the queue and moved nothing, such as for a message that was already
  /// gone. Every move leaves a relocation, also if the server did not say where the message went.
  func endedWithoutMove(_ id: UUID, original: InboxMessage) -> Bool {
    pending?.contains { $0.id == id.uuidString } != true
      && relocations?.contains { $0.from == original.id } != true
  }

  func permits(_ id: UUID, original: InboxMessage) -> Bool {
    if pending?.contains(where: { $0.id == id.uuidString && $0.attempts == 0 }) == true {
      return true
    }
    guard let target = try? restoreTarget(original) else { return false }
    let folder = original.imapFolder
    return target.valid && canMove(to: folder) && target.folder != folder
      && pending?.contains { $0.message.id == target.id && $0.action.destination != nil } != true
  }

  mutating func undo(
    _ id: UUID, original: InboxMessage, owner: MailboxOwner, spam: Bool, notSpam: Bool
  ) throws -> UUID? {
    if let index = pending?.firstIndex(where: { $0.id == id.uuidString && $0.attempts == 0 }) {
      pending?.remove(at: index)
      return nil
    }
    let message = try restoreTarget(original)
    let folder = original.imapFolder
    let restore: GmailAction =
      folder == "INBOX" ? .restore(from: message.folder) : .move(to: folder, from: message.folder)
    let inverse = UUID()
    try enqueue(
      restore, id: inverse, message: message, owner: owner, protectingDraft: spam,
      folderRole: notSpam ? "junk" : nil)
    return inverse
  }

  private func restoreTarget(_ original: InboxMessage) throws -> Message {
    guard let target = relocations?.last(where: { $0.from == original.id })?.to else {
      throw MailboxFailure.invalidated
    }
    let parts = target.split(separator: ".", maxSplits: 2)
    guard parts.count == 3, let validity = UInt32(parts[0]), let uid = UInt32(parts[1]) else {
      throw MailboxFailure.invalidated
    }
    // What is saved of it there also names its Thread.
    if let known = cache(String(parts[2]))?.messages.first(where: { $0.id == target })
      ?? arrivals?.last(where: { $0.id == target })?.moved
    {
      return known
    }
    return Message(
      id: target, folder: String(parts[2]), uidValidity: validity, uid: uid,
      sender: original.sender, address: original.address, subject: original.subject,
      preview: original.preview,
      receivedAt: original.receivedAt, unread: original.unread,
      thread: original.thread?.rawValue)
  }
}
