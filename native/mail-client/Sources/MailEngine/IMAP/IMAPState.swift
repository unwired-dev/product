import Foundation
import MailDomain

extension InboxMessage {
  // IMAP ids include UIDVALIDITY, UID and the entire folder name, which may contain dots.
  var imapFolder: String { String(id.split(separator: ".", maxSplits: 2).last ?? "") }
}

// Same encrypted v1 document and segment format as imap-model.ts. Unknown
// top-level fields (including invitation responses) survive every commit.
struct IMAPState: Codable, Sendable {
  struct Folder: Codable {
    let name: String
    var roles: [String]
    let selectable: Bool
    let delimiter: String?
    var priority: Int { name == "INBOX" ? 0 : roles.isEmpty ? 2 : 1 }
    /// Whether a move into this mailbox looks for its copy here. Sent and All Mail can hold a message
    /// that is also elsewhere, so there it could not tell a copy that a rule filed.
    var holdsCopies: Bool { selectable && Set(roles).isDisjoint(with: ["sent", "drafts", "all"]) }
    /// Whether a Mail Rule can move mail here from the Inbox. None may discard it, also not by Archive
    /// when the server gives one folder both roles. The roles must include the person's choices.
    var takesRules: Bool {
      name != "INBOX" && holdsCopies && Set(roles).isDisjoint(with: ["junk", "trash"])
    }
    // A folder chosen for one role that the server marks with the other is neither.
    var removal: String? {
      let found = Set(roles).intersection(["junk", "trash"])
      return found.count == 1 ? found.first : nil
    }
  }

  struct Message: Codable, Equatable {
    let id, folder: String
    let uidValidity, uid: UInt32
    let sender, address, subject, preview, receivedAt: String
    var unread: Bool
    var flagged: Bool?
    var recipients: [String]?
    var sentAt: String?
    var draft: Bool?
    var messageID: String?
    // Whether the server answered that it has no usable Message-ID. False: it was asked and did not
    // answer. Older apps save neither.
    var nameless: Bool?
    var thread: String?
    var attachment: Bool?
    var list: String?
    var left: Bool?
    /// Whether `address` is only the first of several senders.
    var severalSenders: Bool?
    /// The addresses in the To and Cc of Inbox mail. The document has them beside the messages.
    var addressees: [String]?

    var valid: Bool {
      uidValidity > 0 && uid > 0 && !folder.isEmpty
        && id.utf8.elementsEqual("\(uidValidity).\(uid).\(folder)".utf8)
    }

    var withoutAddressees: Self {
      var copy = self
      copy.addressees = nil
      return copy
    }

    /// Saved by an older app without the Message-ID that it can have.
    var unidentified: Bool { messageID == nil && nameless != true && left != true }

    /// Whether this is a server's copy of the same message. The React Native app saved no
    /// Message-ID. The time then tells copies in two folders apart from two messages in one.
    func repeats(_ other: Self) -> Bool {
      if id == other.id { return true }
      guard address == other.address, subject == other.subject else { return false }
      guard let messageID, let known = other.messageID else {
        return receivedAt == other.receivedAt && folder != other.folder
      }
      return messageID == known
    }

    /// Whether both name the same Message-ID, which a server can also give to another message.
    func names(_ other: Self) -> Bool {
      messageID != nil && messageID == other.messageID && repeats(other)
    }

    /// The rows of each message together, first by Message-ID. A folder never holds a copy of its
    /// own mail, so of its rows without one, each message takes one.
    static func grouped(_ rows: [Self]) -> [[Self]] {
      var groups = [[Self]]()
      for row in rows where row.messageID != nil {
        if let index = groups.firstIndex(where: { $0.contains(where: row.names) }) {
          groups[index].append(row)
        } else {
          groups.append([row])
        }
      }
      let unnamed = Dictionary(grouping: rows.filter { $0.messageID == nil }, by: \.folder)
      for (_, rows) in unnamed.sorted(by: { $0.key < $1.key }) {
        let rows = rows.sorted { $0.id < $1.id }
        let taken = matched(rows, to: groups)
        for (index, row) in taken { groups[index].append(rows[row]) }
        let placed = Set(taken.values)
        groups += rows.indices.filter { !placed.contains($0) }.map { [rows[$0]] }
      }
      return groups
    }

    /// Which of one folder's rows can be a copy of each message, one each and as many as can be.
    static func matched(_ rows: [Self], to groups: [[Self]]) -> [Int: Int] {
      let choices = rows.map { row in
        groups.indices.filter { index in
          groups[index].contains(where: row.repeats)
            && !groups[index].contains { $0.folder == row.folder }
        }
      }
      var taken = [Int: Int]()
      // A row can take a message whose row has another choice.
      func place(_ row: Int, _ tried: inout Set<Int>) -> Bool {
        for index in choices[row] where tried.insert(index).inserted {
          if let other = taken[index], !place(other, &tried) { continue }
          taken[index] = row
          return true
        }
        return false
      }
      for row in rows.indices {
        var tried = Set<Int>()
        _ = place(row, &tried)
      }
      return taken
    }

    var row: InboxMessage {
      var labels = [folder == "INBOX" ? folder : "imap:" + folder]
      if unread { labels.append("UNREAD") }
      if flagged == true { labels.append("STARRED") }
      var message = InboxMessage(
        id: id, thread: .init(rawValue: thread ?? id), sender: sender, address: address,
        subject: subject,
        preview: preview, receivedAt: receivedAt, labels: labels, recipients: recipients,
        attachment: attachment, list: list, draft: draft, sentAt: sentAt)
      message.severalSenders = severalSenders
      message.addressees = addressees
      return message
    }
  }

  struct Cache: Codable {
    struct Departure: Codable {
      let uid: UInt32
      // An older window may lack the ID, and history can be temporarily unreadable.
      var messageID: String?
    }

    let uidValidity: UInt32
    let uidNext: UInt64
    var messages: [Message]
    let whole: Bool?
    let synchronizedAt: String?
    var departures: [Departure]?
    // Whether each row's flags were read from the server, and history was told of them. Nil from an
    // older app, whose window could miss a draft flag or what that app then moved there.
    var flagsRead: Bool?

    // The Inbox can lose a UID before history downloads it, or after history prunes it.
    // Keep only its identity, bounded like the window and scoped to this UIDVALIDITY.
    mutating func remember(_ removed: [Message]) {
      var previous = departures ?? []
      var seen = Set<UInt32>()
      var recent = [Departure]()
      var older = [Departure]()
      for row in removed {
        guard row.folder == "INBOX", row.uidValidity == uidValidity, seen.insert(row.uid).inserted
        else { continue }
        let messageID = row.messageID ?? messages.first(where: { $0.id == row.id })?.messageID
        // The UID reserves its place at departure. A later history read fills the
        // missing identity without changing that order.
        if let index = previous.firstIndex(where: { $0.uid == row.uid }) {
          if previous[index].messageID == nil { previous[index].messageID = messageID }
          continue
        }
        let departure = Departure(uid: row.uid, messageID: messageID)
        // Pruning a previously confirmed departure can fill a gap, but must not
        // displace newer evidence for a message that left before backfill.
        if row.left == true { older.append(departure) } else { recent.append(departure) }
      }
      guard !seen.isEmpty else { return }
      departures = Array((recent + previous + older).prefix(200))
    }
  }

  struct Mailbox: Codable { let name: String; var cache: Cache }
  struct Capabilities: Codable {
    let moves, idle: Bool
    /// Whether the server moves mail in one step. Without it, a move copies and then deletes.
    var atomic: Bool?
  }
  struct Relocation: Codable { let from: String; let to: String? }
  // A message this device moved or copied to a folder: as it was before, and its new ID if the
  // server said so.
  struct Arrival: Codable {
    let folder: String
    var message: Message
    let id: String?

    /// The new UID, while the folder still counts its UIDs as it did then.
    func uid(at validity: UInt32) -> UInt32? {
      let parts = id?.split(separator: ".", maxSplits: 2) ?? []
      return parts.count == 3 && UInt32(parts[0]) == validity ? UInt32(parts[1]) : nil
    }
  }
  var version = 1
  var folders = [Folder]()
  // Whether the last LIST named every folder. Nil before one said so.
  var listsAll: Bool?
  var mailboxes = [Mailbox]()
  var capabilities: Capabilities?
  var pending: [Intent]?
  var partialCopies: [PartialCopy]?
  var relocations: [Relocation]?
  // Those of a folder leave once its window or its whole history has been read again.
  var arrivals: [Arrival]?
  var history: [History]?
  // The parts of earlier histories that could not be read when the folders' histories left them.
  // They stay until they tell which bodies go.
  var unopened: [History]?
  // Moves of this connection's messages into another connection (cross-provider Move).
  var transfers: [Transfer]?
  var rules: RuleRun?
  // As for Gmail.
  var endings: [UUID]?
  /// As for Gmail. An older build drops a field that it does not know from the messages.
  var addressees: [String: [String]]?
  // The messages of the windows that `decode` left out. Their bodies go with the next commit.
  var retired = Set<String>()
  private enum CodingKeys: String, CodingKey {
    case version, folders, listsAll, mailboxes, capabilities, pending, partialCopies, relocations
    case arrivals, history, unopened, transfers, rules, endings, addressees
  }

  static func decode(_ text: String?) throws -> Self {
    guard let text else { return Self() }
    guard var state = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)),
      state.version == 1,
      Set(state.mailboxes.map(\.name)).count == state.mailboxes.count,
      Set(state.folders.map(\.name)).count == state.folders.count,
      Set((state.history ?? []).map(\.folder)).count == (state.history ?? []).count,
      Set((state.pending ?? []).map(\.id)).count == (state.pending ?? []).count,
      state.mailboxes.allSatisfy({ box in
        box.cache.uidValidity > 0 && box.cache.messages.count <= 200
          && Set(box.cache.messages.map(\.id)).count == box.cache.messages.count
          && box.cache.messages.allSatisfy {
            $0.valid && $0.folder.utf8.elementsEqual(box.name.utf8)
              && $0.uidValidity == box.cache.uidValidity
          }
      }), state.pending?.allSatisfy(\.valid) != false, state.history?.allSatisfy(\.valid) != false,
      state.unopened?.allSatisfy(\.valid) != false
    else { throw MailboxFailure.unavailable }
    let transfers = state.transfers ?? []
    guard Set(transfers.map(\.id)).count == transfers.count,
      Set(transfers.map(\.message.id)).count == transfers.count,
      transfers.allSatisfy({ $0.valid && IMAPState.message($0.message) != nil })
    else { throw MailboxFailure.invalidated }
    // The React Native app can download a folder again under a new UIDVALIDITY and keep its window
    // from before. The folder no longer has that mail.
    for pass in state.history ?? [] {
      guard
        let old = state.mailboxes.firstIndex(where: {
          $0.name.utf8.elementsEqual(pass.folder.utf8) && $0.cache.uidValidity < pass.uidValidity
        })
      else { continue }
      state.retired.formUnion(state.mailboxes.remove(at: old).cache.messages.map(\.id))
    }
    state.settleRenumbered()
    let addressees = state.addressees
    state.addressees = nil
    state.setAddressees { addressees?[$0] }
    state.rules?.restoreAddressees { $0.original?.addressees }
    return state
  }

  /// Of the saved Inbox and of mail that waits for the rules.
  private mutating func setAddressees(_ value: (String) -> [String]?) {
    if let box = mailboxes.firstIndex(where: { $0.name == "INBOX" }) {
      for i in mailboxes[box].cache.messages.indices {
        mailboxes[box].cache.messages[i].addressees = value(mailboxes[box].cache.messages[i].id)
      }
    }
    for i in (rules?.waiting ?? []).indices {
      guard let id = rules?.waiting[i].original?.id else { continue }
      rules?.waiting[i].original?.addressees = value(id)
    }
  }

  func encoded(over text: String?) throws -> String {
    var saved = self
    let addressed = Dictionary(
      ((cache("INBOX")?.messages ?? []) + (rules?.waiting ?? []).compactMap(\.original)).compactMap
      {
        row in row.addressees.map { (row.id, $0) }
      }, uniquingKeysWith: { first, _ in first })
    saved.addressees = addressed.isEmpty ? nil : addressed
    saved.setAddressees { _ in nil }
    var values =
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any] ?? [:]
    if let text, let old = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    {
      for (key, value) in old
      where values[key] == nil
        && ![
          "pending", "partialCopies", "history", "unopened", "relocations", "arrivals",
          "transfers", "addressees",
        ].contains(key)
      {
        values[key] = value
      }
    }
    return String(decoding: try JSONSerialization.data(withJSONObject: values), as: UTF8.self)
  }

  /// The Inbox no longer has the mail from before the server renumbered it.
  mutating func settleRenumbered() {
    guard let validity = cache("INBOX")?.uidValidity ?? pass("INBOX")?.uidValidity else { return }
    settle { $0.uidValidity != validity }
  }

  /// The server no longer has this mail in the Inbox. The window drops it at its next refresh.
  mutating func settle(gone: (Message) -> Bool) {
    let waiting = (rules?.waiting ?? []).compactMap(\.original).filter(gone)
    rules?.settle(left: Set(waiting.map(\.id)))
    guard let box = mailboxes.firstIndex(where: { $0.name == "INBOX" }) else { return }
    for i in mailboxes[box].cache.messages.indices where gone(mailboxes[box].cache.messages[i]) {
      mailboxes[box].cache.messages[i].addressees = nil
    }
  }

  /// The server lists these. Some servers keep a message's UID when it moves, so one that comes back
  /// to a folder has the ID it had there before.
  mutating func returned(_ rows: some Sequence<Message>) {
    let ids = Set(rows.map(\.id))
    relocations?.removeAll { ids.contains($0.from) }
  }

  func cache(_ folder: String) -> Cache? {
    mailboxes.first { $0.name.utf8.elementsEqual(folder.utf8) }?.cache
  }

  // An older window can lack the Message-ID of what this device moved. History then knows it, until
  // it drops the row.
  mutating func identify(_ departed: [Message]) {
    arrivals = arrivals?.map { arrival in
      var arrival = arrival
      arrival.message.messageID =
        arrival.message.messageID
        ?? departed.first { $0.id == arrival.message.id }?.messageID
      return arrival
    }
  }

  /// Whether the folder has saved mail whose Message-IDs are still to be read.
  func unidentified(_ folder: String, skipping skipped: Set<String>) -> Bool {
    pass(folder)?.segments.contains { $0.identified != true && !skipped.contains($0.name) } == true
      || cache(folder)?.messages.contains { $0.unidentified && !skipped.contains($0.id) } == true
  }

  /// An older app's window lacks the Message-IDs that history has since read.
  mutating func identifyWindow(_ folder: String, validity: UInt32, from rows: [Message]) {
    guard
      let box = mailboxes.firstIndex(where: {
        $0.name.utf8.elementsEqual(folder.utf8) && $0.cache.uidValidity == validity
      })
    else { return }
    let known = Dictionary(rows.map { ($0.uid, $0) }, uniquingKeysWith: { $1 })
    for index in mailboxes[box].cache.messages.indices
    where mailboxes[box].cache.messages[index].unidentified {
      guard let row = known[mailboxes[box].cache.messages[index].uid] else { continue }
      mailboxes[box].cache.messages[index].messageID = row.messageID
      mailboxes[box].cache.messages[index].nameless = row.nameless
    }
  }

  func snapshot() -> InboxState {
    var state = InboxState(checkpoint: .init(kind: "imap"))
    state.imap = self
    state.transfers = transfers
    state.messages = visible(cache("INBOX")?.messages ?? [])
    state.labels = folders.filter { $0.selectable && $0.name != "INBOX" }.map {
      .init(id: $0.name, name: $0.name)
    }
    state.views = mailboxes.filter { $0.name != "INBOX" }.map {
      .init(label: $0.name, messages: visible($0.cache.messages))
    }
    return state
  }

  func visible(_ messages: [Message]) -> [InboxMessage] {
    messages.compactMap { original in
      var message = original
      // A message moving to another connection has left every view of this one.
      guard message.left != true, relocations?.contains(where: { $0.from == message.id }) != true,
        transfers?.contains(where: { $0.message.id == message.id }) != true
      else { return nil }
      for item in pending ?? [] where item.message.id == message.id {
        guard item.action.destination == nil else { return nil }
        item.action.apply(to: &message)
      }
      if message.recipients != nil && !folders.retainsRecipients(in: message.folder) {
        message.recipients = nil
        message.sentAt = nil
      }
      return message.row
    }
  }

  static func rows(
    _ page: [IMAPReader.Envelope], folder: String, validity: UInt32, limit: Int, sent: Bool = false
  ) throws -> [Message] {
    guard validity > 0, page.count <= limit, Set(page.map(\.uid)).count == page.count else {
      throw MailboxFailure.unavailable
    }
    func date(_ milliseconds: Double) -> String {
      Date(timeIntervalSince1970: milliseconds / 1000).ISO8601Format(
        .init(includingFractionalSeconds: true))
    }
    return try page.sorted { $0.uid > $1.uid }.map { item in
      guard item.uid > 0, (0...253402300799999).contains(item.received) else {
        throw MailboxFailure.unavailable
      }
      let flags = Set(item.flags.map { $0.lowercased() })
      let messageID = item.validMessageID
      let thread =
        item.references?.first(where: isMessageID)
        ?? item.inReplyTo.flatMap { isMessageID($0) ? $0 : nil } ?? messageID
      let mixed =
        item.contentTypes?.contains {
          $0.split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces)
            .lowercased() == "multipart/mixed"
        } == true
      let list = item.listIds.map {
        $0.first?.firstMatch(of: #/<([^<>\s]+)>/#)?.1.lowercased() ?? ""
      }
      var seen = Set<String>()
      let recipients =
        sent
        ? item.recipients.map { $0.lowercased() }.filter { !$0.isEmpty && seen.insert($0).inserted }
        : nil
      let when =
        item.sent.flatMap { (0...253402300799999).contains($0) ? $0 : nil } ?? item.received
      return Message(
        id: "\(validity).\(item.uid).\(folder)", folder: folder, uidValidity: validity,
        uid: item.uid,
        sender: item.sender.isEmpty ? item.address : item.sender, address: item.address,
        subject: item.subject,
        preview: "", receivedAt: date(item.received), unread: !flags.contains("\\seen"),
        flagged: flags.contains("\\flagged"),
        recipients: recipients, sentAt: sent ? date(when) : nil,
        draft: flags.contains("\\draft") ? true : nil,
        messageID: messageID, nameless: messageID == nil ? true : nil,
        thread: thread, attachment: mixed ? true : nil, list: list,
        severalSenders: item.severalSenders, addressees: folder == "INBOX" ? item.addressees : nil)
    }
  }
}

extension [IMAPState.Folder] {
  // Choices are specific to this connection incarnation. Never persist them as LIST attributes.
  func isDrafts(_ name: String) -> Bool {
    contains { $0.name.utf8.elementsEqual(name.utf8) && $0.roles.contains("drafts") }
  }

  func resolving(_ choices: [String: String]) -> Self {
    var result = self
    for role in ["junk", "trash"] {
      guard let name = choices[role],
        !contains(where: { $0.selectable && $0.roles.contains(role) }),
        let index = firstIndex(where: { $0.selectable && $0.name.utf8.elementsEqual(name.utf8) })
      else { continue }
      result[index].roles.append(role)
    }
    return result
  }

  func retainsRecipients(in name: String) -> Bool {
    unique("sent")?.utf8.elementsEqual(name.utf8) == true
      && !contains {
        $0.name.utf8.elementsEqual(name.utf8) && $0.roles.contains("all")
      }
  }

  func unique(_ role: String) -> String? {
    let matches = filter { $0.selectable && $0.roles.contains(role) }
    return matches.count == 1 ? matches[0].name : nil
  }
}
