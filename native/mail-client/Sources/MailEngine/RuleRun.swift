import Foundation
import MailDomain

/// What this device's Mail Rules have handled, saved with the mailbox so that no launch repeats it.
struct RuleRun: Codable, Equatable {
  /// What the change of a rule needs to know after it was queued.
  struct Origin: Codable, Equatable {
    enum Read: String, Codable { case no, maybe, yes }

    /// Whether the same rules marked the message as read. If not, the person read it, and it is
    /// left alone. After a lost reply nobody knows who did: the rules finish their work, so that the
    /// message does not stay in the Inbox as read, but never mark it as unread.
    var read = Read.no
    /// The ID of that Mark as Read. A list from before the rule is done can still show it.
    var reader: String?
    /// The provider's version of the message when the rules took it, or after their last change to it.
    /// Another one means that the message was changed elsewhere since. Nil for IMAP.
    var version: String?
  }

  /// A message that is being moved here from another mailbox. The copy can arrive before the move
  /// knows its ID, and a rule that moved it would hide it from the move, which then makes another.
  struct Import: Codable, Equatable {
    let id: UUID
    let key: String
    let received: String
    /// With brackets, as IMAP gives it. Nil for the other providers, whose lists leave it out.
    let messageID: String?
    var until: String
    /// The copy in an IMAP Inbox, once known. It can leave and return with another ID before a refresh
    /// shows it.
    var copy: String?

    init(
      _ id: UUID, of message: InboxMessage, messageID: String?, until: String, copy: String? = nil
    ) {
      (self.id, key, received) = (id, Self.keys(message)[0], message.receivedAt)
      (self.messageID, self.until, self.copy) = (messageID, until, copy)
    }

    // Each provider names several senders in its own way. An earlier app took other addresses for one
    // sender, and its saved key can still wait for the copy.
    private static func keys(_ message: InboxMessage) -> [String] {
      let address = message.address.lowercased()
      var senders = [message.severalSenders == true ? "" : address]
      let earlier = address.wholeMatch(of: #/[^\s,;:<>"@]+@[^\s,;:<>"@]+/#) != nil
      if earlier != MailRule.isAddress(address) { senders += ["", address] }
      let subject = message.subject.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      return senders.map { $0 + " " + subject }
    }

    // IMAP drops the fraction of a second.
    private static func second(_ text: String) -> Double? {
      MailboxWorker.instant(text)?.timeIntervalSince1970.rounded(.down)
    }

    /// The server need not give a Message-ID that this device can read. Then the looks tell.
    func matches(_ message: InboxMessage, messageID other: String?) -> Bool {
      let same =
        if let messageID, let other { messageID == other } else { Self.keys(message).contains(key) }
      return same && (copy == nil || Self.second(received) == Self.second(message.receivedAt))
    }
  }

  /// An arrival, whole because the Inbox window can drop it before the rules can be read.
  struct Arrival: Codable, Equatable {
    var message: InboxMessage
    /// What the IMAP queue needs to change it.
    var original: IMAPState.Message?
    /// The provider's version of it when it came.
    var version: String?
    /// Whether the person has yet to hear of it, because more changes followed.
    var unannounced: Bool?
  }

  /// Mail that the rules have seen. Mail that returns to the Inbox keeps its key, so a rule never
  /// takes back what the person moved there.
  var handled = [String]()
  /// Arrivals that came while the rules could not be read, and the Profile whose rules they wait
  /// for.
  var waiting = [Arrival]()
  var imports = [Import]()
  /// The provider no longer knew what changed, so the Inbox is being listed again for this Profile.
  /// Arrivals are then found in that list.
  var relisting: String?
  /// The provider's version of each message when that list first showed it. The app can quit before
  /// the rules run.
  var listed: [String: String]?
  /// When the first listing of the Inbox began. Until one finishes, mail from before it is not new. For
  /// an Inbox from before Mail Rules, when that was last refreshed.
  var began: String?
  /// When an app from before Mail Rules last finished a refresh of this Inbox, at the latest. Mail
  /// received by then is not new, though that app can have seen it leave.
  var updated: String?
  var profile: String?

  static let limit = 500

  // A server gives a returning IMAP message another ID, but keeps when it was received.
  static func key(_ message: IMAPState.Message) -> String {
    message.messageID.map { $0 + " " + message.receivedAt }
      ?? look(message) + (message.nameless == true ? " nameless" : "")
  }

  // An Undo or a search result restores a message without its Message-ID. One that surely has none is
  // never taken for one that has.
  static func look(_ message: IMAPState.Message) -> String {
    message.address + " " + message.subject + " " + message.receivedAt
  }

  /// The list is only cut when a refresh ends, because what it read first can matter until then.
  mutating func handle(_ keys: [String]) {
    let new = Set(keys)
    handled = handled.filter { !new.contains($0) } + keys
  }

  /// Waiting mail that left is not new when it returns.
  mutating func settle(left: Set<String>) {
    let gone = waiting.filter { left.contains($0.message.id) }
    guard !gone.isEmpty else { return }
    handle(gone.map { $0.original.map(Self.key) ?? $0.message.id })
    waiting.removeAll { left.contains($0.message.id) }
  }

  /// Waiting messages are saved without their To and Cc.
  mutating func restoreAddressees(_ saved: (Arrival) -> [String]?) {
    for i in waiting.indices { waiting[i].message.addressees = saved(waiting[i]) }
  }

  // IMAP mail that the person moved in has two keys.
  mutating func trim() { handled = handled.suffix(2 * Self.limit) }
}

extension InboxState {
  var ruleRun: RuleRun? {
    get { imap == nil ? rules : imap?.rules }
    set { if imap == nil { rules = newValue } else { imap?.rules = newValue } }
  }

  /// Only the Inbox and mail that waits for the rules keep their To and Cc. Every other copy can
  /// outlive the message's time in the Inbox.
  mutating func leaveOutAddressees() {
    views = views?.map { view in
      var view = view
      view.messages = view.messages.map(\.withoutAddressees)
      return view
    }
    for index in (pending ?? []).indices { pending?[index].message.addressees = nil }
    for index in (transfers ?? []).indices { transfers?[index].message.addressees = nil }
  }

  /// A list or a queued change can be the first to show that mail left the Inbox.
  mutating func settle(departed: Set<String>) {
    rules?.settle(left: departed)
    for i in messages.indices where departed.contains(messages[i].id) {
      messages[i].addressees = nil
    }
  }

  /// A change found the message outside the Inbox after it read `state`. A later refresh knows better.
  mutating func settle(departed id: String, since state: InboxState) {
    if checkpoint == state.checkpoint { settle(departed: [id]) }
  }

  /// Microsoft keeps a message in one folder.
  mutating func settle(located rows: [InboxMessage], in folder: String) {
    if folder != "INBOX" { settle(departed: Set(rows.map(\.id))) }
  }

  /// `ids` are all of the mail in the Inbox, so waiting mail that is not among them has left.
  mutating func settle(whole ids: Set<String>) {
    settle(departed: Set((rules?.waiting ?? []).map(\.message.id)).subtracting(ids))
  }

  /// Whether the saved Inbox or mail that waits for the rules has the To and Cc of this message.
  func addressed(_ id: String) -> Bool {
    (messages + (rules?.waiting ?? []).map(\.message)).contains {
      $0.id == id && $0.addressees?.isEmpty == false
    }
  }

  /// IMAP's `messages` leave out mail that a queued change moves away.
  var savedInbox: [InboxMessage] { imap?.cache("INBOX")?.messages.map(\.row) ?? messages }

  var inboxRefreshed: String? {
    imap.map { $0.cache("INBOX")?.synchronizedAt } ?? synchronizedAt
  }

  /// Mail that the first listing of the Inbox found, or that the person moved here from another
  /// mailbox. It is not new, but a provider can later report it as if it were. `recent` leaves out
  /// what is too old to be taken for an arrival. Arrivals that wait for the rules are still new.
  mutating func settle(_ ids: [String], recent: String = "") {
    let waiting = Set((ruleRun?.waiting ?? []).map(\.message.id))
    let keys = savedInbox.filter {
      $0.receivedAt >= recent && !waiting.contains($0.id)
    }.map(ruleKey)
    guard !(ids + keys).isEmpty else { return }
    var run = ruleRun ?? RuleRun()
    run.handle(ids + keys)
    ruleRun = run
  }

  /// Mail that leaves the saved Inbox is not new when it returns, whatever took it out. Without this,
  /// only the end of a refresh records what the Inbox holds. `left` is what the provider says.
  mutating func settle(leaving before: InboxState, left: Set<String>, recent: String) {
    let kept = Set((savedInbox + (ruleRun?.waiting ?? []).map(\.message)).map(\.id))
    // Newer mail pushes the oldest out of a full window, but not out of the Inbox. Gmail and Microsoft
    // can still name it as new. IMAP never does.
    let oldest =
      imap == nil && savedInbox.count >= 200 ? savedInbox.max(by: InboxMessage.newer) : nil
    settle(
      moved: Set(
        before.savedInbox.filter { row in
          row.receivedAt >= recent && !kept.contains(row.id)
            && (left.contains(row.id) || oldest.map { InboxMessage.newer(row, $0) } != false)
        }.map(before.ruleKey)))
  }

  /// Queues what `rules` do with `arrivals`, and with mail that waited for the rules. Nil rules
  /// could not be read, so the arrivals wait. Mail received before `cutoff` was only moved in, which
  /// is the person's choice. `versions` are the provider's, by message. While `more` of the history
  /// follows, arrivals wait without an announcement. Returns the mail to announce.
  mutating func run(
    _ rules: [MailRule]?, on arrivals: [InboxMessage], since cutoff: String = "",
    versions: [String: String] = [:], more: Bool = false,
    owner: MailboxOwner, roles: Set<String>, choices: [String: String]
  ) -> [InboxMessage] {
    var run = ruleRun ?? RuleRun()
    let before = run
    defer { if run != before { ruleRun = run } }
    // The mailbox can have moved to another Profile, whose rules never run on this one's mail.
    if run.profile != owner.profile {
      run.handle(run.waiting.map { Self.ruleKey($0.message, $0.original) })
      run.waiting = []
    }
    run.profile = owner.profile
    let arriving = Set(arrivals.map(\.id))
    // A copy that the Inbox shows is known by its ID, so what else looks like it is new.
    run.imports.removeAll { $0.copy.map { inboxMessage($0) != nil } == true }
    let (imported, received) = arrivals.reduce(into: ([InboxMessage](), [InboxMessage]())) {
      let (message, messageID) = ($1, inboxMessage($1.id)?.messageID)
      if run.imports.contains(where: { $0.matches(message, messageID: messageID) }) {
        $0.0.append(message)
      } else {
        $0.1.append(message)
      }
    }
    // What the person is moving into the Inbox is not new either.
    let restored =
      (pending ?? []).filter { $0.rule == nil && $0.action.add.contains("INBOX") }.map(\.message.id)
      + (imap?.pending ?? []).filter { $0.rule == nil && $0.action.destination == "INBOX" }
      .map { RuleRun.key($0.message) }
    run.handle(imported.map(ruleKey) + restored)
    let came = Dictionary(
      run.waiting.map { ($0.message.id, $0.version) }, uniquingKeysWith: { first, _ in first })
    let updated = run.updated ?? ""
    // A server gives an IMAP message that returns another ID, also while the first one waits. One that
    // waited is not checked again, because another that came with it can look the same.
    let known = Set(
      run.handled
        + run.waiting.filter { !arriving.contains($0.message.id) }.flatMap {
          [Self.ruleKey($0.message, $0.original), $0.message.id]
        })
    let new = received.filter {
      $0.receivedAt >= cutoff && $0.receivedAt > updated && $0.draft != true
    }.map {
      RuleRun.Arrival(
        message: $0, original: inboxMessage($0.id), version: came[$0.id] ?? versions[$0.id],
        unannounced: more ? true : nil)
    }.filter { $0.original == nil || !Self.ruleKeys($0).contains(where: known.contains) }
    guard let rules else {
      var waiting = run.waiting.filter { !arriving.contains($0.message.id) }
      let late = more ? [] : waiting.filter { $0.unannounced == true }.map(\.message)
      if !more { for i in waiting.indices { waiting[i].unannounced = nil } }
      waiting += new
      // What follows can say that waiting mail was read or filed, so none is dropped before.
      if !more {
        // By now it is known whose Gmail and Microsoft mail is, and `handled` forgets.
        let handled = Set(run.handled)
        waiting.removeAll { handled.contains($0.message.id) }
        waiting.sort { InboxMessage.newer($1.message, $0.message) }
        waiting = waiting.suffix(RuleRun.limit)
      }
      run.waiting = waiting
      let held = Set(more ? new.map(\.message.id) : [])
      return late + arrivals.filter { !held.contains($0.id) }
    }
    let late = stillNew(run.waiting.filter { !arriving.contains($0.message.id) })
    run.waiting = []
    var seen = Set(run.handled)
    var handled = [String]()
    var taken = Set<String>()
    let mailbox = MailRule.Mailbox(owner)
    for arrival in late + new {
      let message = arrival.message
      guard seen.insert(message.id).inserted else { continue }
      handled.append(Self.ruleKey(message, arrival.original))
      let actions = rules.filter {
        $0.accepts(
          message, in: mailbox,
          oneSender: arrival.original?.severalSenders != true && message.severalSenders != true)
      }.compactMap { self.actions(of: $0, roles: roles, choices: choices) }
      if queue(Self.merged(actions), on: arrival, owner: owner, choices: choices) {
        taken.insert(message.id)
      }
    }
    run.handle(handled)
    return (late.filter { $0.unannounced == true }.map(\.message) + arrivals)
      .filter { !taken.contains($0.id) }
  }

  /// Mail that the provider says was put into the Inbox or marked as unread after it came, or has left.
  /// The saved Inbox need not hold it.
  mutating func settle(moved: Set<String>) {
    guard !moved.isEmpty else { return }
    var run = ruleRun ?? RuleRun()
    run.handle(moved.sorted())
    ruleRun = run
  }

  /// Waiting mail that was read or has left the Inbox is no longer new, also if it returns. `left` is
  /// what the provider says, because a full window drops new mail too. While `more` changes follow, the
  /// window can be incomplete.
  mutating func settleWaiting(left: Set<String>, more: Bool) {
    guard var run = ruleRun, !run.waiting.isEmpty else { return }
    let kept = run.waiting.filter { !left.contains($0.message.id) }
    let new = more ? kept : stillNew(kept)
    let ids = Set(new.map(\.message.id))
    run.handle(
      run.waiting.filter { !ids.contains($0.message.id) }
        .map { Self.ruleKey($0.message, $0.original) })
    run.waiting = new
    ruleRun = run
  }

  /// Mail that the person marks as read or unread, moves or takes a label off before the rules take it
  /// is theirs, also if they take that back before a refresh shows it. A list can show an arrival before the provider's
  /// changes name it. `recent` leaves out what is too old to be taken for an arrival.
  mutating func settleChanged(recent: String = "") {
    let changed =
      (pending ?? []).filter {
        $0.rule == nil
          && ([.move, .unlabel].contains($0.action.kind)
            || !Set($0.action.add + $0.action.remove).isDisjoint(with: ["INBOX", "UNREAD"]))
      }.map(\.message) + (transfers ?? []).map(\.message)
    // A move into the Inbox can have worked though its reply was lost, also if the person gives it up.
    let originals = (imap?.pending ?? []).filter {
      $0.rule == nil && ($0.message.folder == "INBOX" || $0.action.destination == "INBOX")
        && ($0.action.destination != nil || [.read, .unread].contains($0.action.kind))
    }.map(\.message)
    guard !changed.isEmpty || !originals.isEmpty else { return }
    settleWaiting(left: Set(changed.map(\.id) + originals.map(\.id)), more: true)
    let keys =
      changed.filter { $0.receivedAt >= recent }.map(\.id)
      + originals.filter { $0.receivedAt >= recent }.map(RuleRun.key)
    settle(moved: Set(keys).subtracting(ruleRun?.handled ?? []))
  }

  /// The waiting mail that is unread in the Inbox, as far as this device knows. The queue checks
  /// again before it changes mail that the full window no longer lists.
  func stillNew(_ waiting: [RuleRun.Arrival]) -> [RuleRun.Arrival] {
    guard !waiting.isEmpty else { return [] }
    let rows = Dictionary(projectedWindow.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    let saved = imap?.cache("INBOX")?.messages.map(\.id) ?? messages.map(\.id)
    return waiting.compactMap { arrival in
      let id = arrival.message.id
      guard let row = rows[id] else {
        return saved.count >= 200 && !saved.contains(id) ? arrival : nil
      }
      guard row.unread, row.inView("INBOX") else { return nil }
      var arrival = arrival
      let addressees = arrival.message.addressees
      arrival.message = row
      // A queued change can put back a row without them.
      arrival.message.addressees = row.addressees ?? addressees
      return arrival
    }
  }

  /// What a finished new listing shows of the mail that came since `cutoff`. One that began in
  /// another Profile shows nothing that is new to this one.
  mutating func relisted(since cutoff: String, profile: String) -> [InboxMessage] {
    guard let began = ruleRun?.relisting else { return [] }
    ruleRun?.relisting = nil
    ruleRun?.listed = nil
    guard began == profile else {
      settle([], recent: cutoff)
      return []
    }
    // The first listing can have been full, so that it left out mail from just before it.
    let since = max(cutoff, ruleRun?.began ?? "")
    return projectedWindow.filter {
      $0.unread && $0.inView("INBOX") && $0.receivedAt >= since
    }
  }

  private func ruleKey(_ message: InboxMessage) -> String {
    Self.ruleKey(message, inboxMessage(message.id))
  }

  private static func ruleKey(_ message: InboxMessage, _ original: IMAPState.Message?) -> String {
    original.map(RuleRun.key) ?? message.id
  }

  /// What a message that the rules have seen can be known by.
  private static func ruleKeys(_ arrival: RuleRun.Arrival) -> [String] {
    [ruleKey(arrival.message, arrival.original), arrival.message.id]
      + (arrival.original.map { [RuleRun.look($0)] } ?? [])
  }

  private func inboxMessage(_ id: String) -> IMAPState.Message? {
    imap?.cache("INBOX")?.messages.first { $0.id == id }
  }

  /// Whether a rule can move mail into this folder.
  func takes(_ folder: String, choices: [String: String]) -> Bool {
    if let imap {
      return imap.folders.resolving(choices).contains {
        $0.takesRules && $0.name.utf8.elementsEqual(folder.utf8)
      }
    }
    let move = Pending.Change(.move(to: folder, from: "INBOX"))
    return isGraph ? move.graphValid : move.valid
  }

  /// Without MOVE, two devices could each leave a copy.
  var movesAtOnce: Bool { imap == nil || imap?.capabilities?.atomic == true }

  /// Nil when this mailbox cannot do all of it. Half a rule could hide mail, such as by marking it
  /// read without moving it.
  private func actions(of rule: MailRule, roles: Set<String>, choices: [String: String])
    -> [GmailAction]?
  {
    let moves = movesAtOnce
    func named(_ name: String) -> String? {
      let found = (labels ?? []).filter { $0.name == name }
      return found.count == 1 ? found[0].id : nil
    }
    var actions = [GmailAction]()
    for action in rule.actions {
      switch action {
      case .read: actions.append(.read)
      case .archive:
        let offered =
          isGraph
          ? roles.contains("ARCHIVE")
          : imap.map {
            $0.folders.unique("archive").map { takes($0, choices: choices) } == true
          } ?? true
        guard moves, offered else { return nil }
        actions.append(.archive)
      case .move(let name):
        guard moves, let id = named(name), takes(id, choices: choices) else { return nil }
        actions.append(.move(to: id, from: "INBOX"))
      case .label(let name):
        guard imap == nil, !isGraph, let id = named(name) else { return nil }
        actions.append(.label(id))
      }
    }
    return actions
  }

  /// The first rule that moves a message decides where it goes. The move is sent last, because mail
  /// that left the Inbox is the person's. Mark as Read follows the labels, so that a refused label
  /// leaves the message unread.
  private static func merged(_ rules: [[GmailAction]]) -> [GmailAction] {
    var labels = [String](), read: GmailAction?, move: GmailAction?
    for action in rules.joined() {
      switch action {
      case .move, .archive: move = move ?? action
      case .label(let id): if !labels.contains(id) { labels.append(id) }
      default: read = action
      }
    }
    return labels.map(GmailAction.label) + [read, move].compactMap(\.self)
  }

  /// Returns whether the message is no longer unread in the Inbox.
  private mutating func queue(
    _ actions: [GmailAction], on arrival: RuleRun.Arrival, owner: MailboxOwner,
    choices: [String: String]
  ) -> Bool {
    guard !actions.isEmpty else { return false }
    let message = arrival.message
    if var folders = imap {
      guard let original = arrival.original else { return false }
      do {
        for action in actions {
          try folders.enqueue(
            action, id: UUID(), message: original, owner: owner, choices: choices,
            protectingDraft: true, quiet: true, rule: .init())
        }
      } catch { return false }
      imap = folders
    } else {
      let changes = actions.map {
        Pending(
          id: UUID(), owner: owner, message: message, action: .init($0), quiet: true,
          rule: .init(version: arrival.version))
      }
      guard changes.allSatisfy({ isGraph ? $0.action.graphValid : $0.action.valid }),
        (try? validate(message)) != nil
      else { return false }
      pending = (pending ?? []) + changes
    }
    return actions.contains {
      switch $0 {
      case .label: false
      default: true
      }
    }
  }
}

extension InboxState {
  /// The rest of the rule's work is on a message that the rule itself marked as read.
  mutating func ruleMarkedRead(_ id: String, _ read: RuleRun.Origin.Read, by reader: String) {
    for i in (pending ?? []).indices where pending?[i].message.id == id {
      pending?[i].rule?.read = read
      pending?[i].rule?.reader = reader
    }
  }

  /// The person chose Mark as Read after the rule's own was sent. The rest of the rule then leaves the
  /// message and does not take the read back. Returns whether anything of the rule was left.
  mutating func claimRuleRead(_ id: String) -> Bool {
    if imap != nil { return imap?.claimRuleRead(id) == true }
    var claimed = false
    for i in (pending ?? []).indices
    where pending?[i].message.id == id && pending?[i].ruleRead != nil {
      pending?[i].rule?.read = .no
      pending?[i].rule?.reader = nil
      claimed = true
    }
    return claimed
  }

  /// The rest of the rule's work is on the message as this device left it, also while the message waits
  /// for the rules. With `old`, only if nobody had changed it elsewhere before that.
  mutating func ruleChanged(_ id: String, from old: String? = nil, to version: String?) {
    guard let version else { return }
    for i in (pending ?? []).indices where pending?[i].message.id == id {
      if let old, pending?[i].rule?.version != old { continue }
      pending?[i].rule?.version = version
    }
    for i in (rules?.waiting ?? []).indices where rules?.waiting[i].message.id == id {
      if let old, rules?.waiting[i].version != old { continue }
      rules?.waiting[i].version = version
    }
    if let old, rules?.listed?[id] == old { rules?.listed?[id] = version }
  }

  /// Whether a queued change marks the message as read or unread.
  func setsRead(_ id: String) -> Bool {
    pending?.contains { $0.message.id == id && [.read, .unread].contains($0.action.kind) } == true
  }

  /// A rule does all of its work or leaves the message new. After a refusal the rest is not sent,
  /// and a message that a rule already marked as read is unread again. The person's later Mark as Read
  /// or Unread stands, and so does a move out of the Inbox. After the person `reversed` what the rule
  /// did, the message stays as it is. Returns the rule's Mark as Read that no longer holds, unless the
  /// person has set the read state since.
  mutating func abandonRule(after head: Pending, reversed: Bool = false) -> [String] {
    for i in (pending ?? []).indices
    where pending?[i].claimed == true && pending?[i].message.id == head.message.id {
      pending?[i].rule = nil
    }
    let dropped = (pending ?? []).filter { $0.rule != nil && $0.message.id == head.message.id }
    pending?.removeAll { $0.rule != nil && $0.message.id == head.message.id }
    guard !setsRead(head.message.id) else { return [] }
    let reads =
      dropped.filter { $0.action.kind == .read }.map(\.id.uuidString)
      + [head.ruleRead].compactMap(\.self)
    guard !reversed, head.rule?.read == .yes, head.action.kind != .unread,
      pending?.contains(where: {
        $0.message.id == head.message.id && $0.action.remove.contains("INBOX")
      }) != true
    else { return reads }
    // Still a rule's change, so it leaves a Draft and mail that has left the Inbox alone.
    pending?.append(
      Pending(
        id: UUID(), owner: head.owner, message: head.message,
        action: .init(.unread), quiet: true, rule: head.rule))
    return reads
  }
}

extension IMAPState {
  /// As for Gmail's and Microsoft's queue.
  mutating func ruleMarkedRead(_ id: String, _ read: RuleRun.Origin.Read, by reader: String) {
    for i in (pending ?? []).indices where pending?[i].message.id == id {
      pending?[i].rule?.read = read
      pending?[i].rule?.reader = reader
    }
  }

  mutating func claimRuleRead(_ id: String) -> Bool {
    var claimed = false
    for i in (pending ?? []).indices
    where pending?[i].message.id == id && pending?[i].ruleRead != nil {
      pending?[i].rule?.read = .no
      pending?[i].rule?.reader = nil
      claimed = true
    }
    return claimed
  }

  mutating func abandonRule(after head: Intent, reversed: Bool = false) -> [String] {
    pending?.removeAll { $0.rule != nil && $0.message.id == head.message.id }
    let later = (pending ?? []).filter { $0.message.id == head.message.id }
    guard !later.contains(where: { [.read, .unread].contains($0.action.kind) }) else { return [] }
    // Its Mark as Read comes before its move, so none waits after `head`.
    let reads = [head.ruleRead].compactMap(\.self)
    guard !reversed, head.rule?.read == .yes, head.action.kind != .unread,
      !later.contains(where: { $0.action.destination != nil })
    else { return reads }
    pending?.append(
      Intent(
        id: UUID().uuidString, action: .init(kind: .unread, destination: nil),
        message: head.message, attempts: 0, quiet: true, spamUndo: true, owner: head.owner,
        rule: head.rule))
    return reads
  }
}

extension Pending {
  /// The rule's Mark as Read that was sent before this change, which takes it back if it is refused.
  var ruleRead: String? { action.kind == .unread ? nil : rule?.reader }
}

extension IMAPState.Intent {
  var ruleRead: String? { action.kind == .unread ? nil : rule?.reader }
}
