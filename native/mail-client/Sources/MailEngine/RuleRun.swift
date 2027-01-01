import Foundation
import MailDomain

/// What this device's Mail Rules have handled, saved with the mailbox so that no launch repeats it.
struct RuleRun: Codable, Equatable {
  /// What the change of a rule needs to know after it was queued.
  struct Origin: Codable, Equatable {
    /// Whether the same rules marked the message as read before this move.
    var read = false
  }

  /// Mail that the rules have seen. Mail that returns to the Inbox keeps its key, so a rule never
  /// takes back what the person moved there.
  var handled = [String]()
  /// Arrivals that came while the rules could not be read, whole because the Inbox window can drop
  /// them meanwhile, and the Profile whose rules they wait for.
  var waiting = [InboxMessage]()
  var profile: String?

  static let limit = 500

  mutating func handle(_ keys: [String]) {
    handled = Array((handled.filter { !keys.contains($0) } + keys).suffix(Self.limit))
  }
}

extension InboxState {
  /// Queues what `rules` do with `arrivals`, and with mail that waited for the rules. Nil rules
  /// could not be read, so the arrivals wait. Mail received before `cutoff` was only moved in, which
  /// is the person's choice. Returns the arrivals that are still new to the person.
  mutating func run(
    _ rules: [MailRule]?, on arrivals: [InboxMessage], since cutoff: String = "",
    owner: MailboxOwner, roles: Set<String>, choices: [String: String]
  ) -> [InboxMessage] {
    var run = imap?.rules ?? self.rules ?? RuleRun()
    let before = run
    defer {
      if run != before { if imap != nil { imap?.rules = run } else { self.rules = run } }
    }
    // The mailbox can have moved to another Profile, whose rules never run on this one's mail.
    if run.profile != owner.profile { run.waiting = [] }
    run.profile = owner.profile
    let arriving = Set(arrivals.map(\.id))
    let new = arrivals.filter { $0.receivedAt >= cutoff && $0.draft != true }
    guard let rules else {
      run.waiting = Array(
        (run.waiting.filter { !arriving.contains($0.id) } + new).suffix(RuleRun.limit))
      return arrivals
    }
    let late = stillNew(run.waiting.filter { !arriving.contains($0.id) })
    run.waiting = []
    var taken = Set<String>()
    let mailbox = MailRule.Mailbox(owner)
    for message in late + new {
      let key = ruleKey(message)
      guard !run.handled.contains(key) else { continue }
      run.handle([key])
      let actions = rules.filter { $0.accepts(message, in: mailbox) }
        .compactMap { self.actions(of: $0, roles: roles, choices: choices) }
      if queue(Self.merged(actions), on: message, owner: owner, choices: choices) {
        taken.insert(message.id)
      }
    }
    return arrivals.filter { !taken.contains($0.id) }
  }

  /// The waiting mail that is unread in the Inbox, as far as this device knows. The queue checks
  /// again before it changes mail that the full window no longer lists.
  private func stillNew(_ waiting: [InboxMessage]) -> [InboxMessage] {
    guard !waiting.isEmpty else { return [] }
    let rows = Dictionary(projectedWindow.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    let last = messages.count >= 200 ? messages.last?.receivedAt ?? "" : ""
    return waiting.compactMap { message in
      guard let row = rows[message.id] else { return message.receivedAt <= last ? message : nil }
      return row.unread && row.inView("INBOX") ? row : nil
    }
  }

  // A server gives a returning IMAP message another ID, but keeps when it was received.
  private func ruleKey(_ message: InboxMessage) -> String {
    guard let original = inboxMessage(message.id) else { return message.id }
    return (original.messageID ?? original.address + " " + original.subject) + " "
      + original.receivedAt
  }

  private func inboxMessage(_ id: String) -> IMAPState.Message? {
    imap?.cache("INBOX")?.messages.first { $0.id == id }
  }

  /// Nil when this mailbox cannot do all of it. Half a rule could hide mail, such as by marking it
  /// read without moving it.
  private func actions(of rule: MailRule, roles: Set<String>, choices: [String: String])
    -> [GmailAction]?
  {
    // Without MOVE, two devices could each leave a copy.
    let moves = imap == nil || imap?.capabilities?.atomic == true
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
          : imap.map { $0.folders.resolving(choices).unique("archive") != nil } ?? true
        guard moves, offered else { return nil }
        actions.append(.archive)
      case .move(let name):
        guard moves, let id = named(name) else { return nil }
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
    _ actions: [GmailAction], on message: InboxMessage, owner: MailboxOwner,
    choices: [String: String]
  ) -> Bool {
    guard !actions.isEmpty else { return false }
    let read = actions.contains { Pending.Change($0).kind == .read }
    func origin(_ action: GmailAction) -> RuleRun.Origin {
      .init(read: read && Pending.Change(action).kind != .read)
    }
    if var folders = imap {
      guard let original = inboxMessage(message.id) else { return false }
      do {
        for action in actions {
          try folders.enqueue(
            action, id: UUID(), message: original, owner: owner, choices: choices,
            protectingDraft: true, quiet: true, rule: origin(action))
        }
      } catch { return false }
      imap = folders
    } else {
      let changes = actions.map {
        Pending(
          id: UUID(), owner: owner, message: message, action: .init($0), quiet: true,
          rule: origin($0))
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
  /// A rule does all of its work or leaves the message new. After a refusal the rest is not sent,
  /// and a message that a rule already marked as read is unread again. A later choice of the person
  /// stands.
  mutating func abandonRule(after head: Pending, inInbox: Bool) {
    pending?.removeAll { $0.rule != nil && $0.message.id == head.message.id }
    guard head.rule?.read == true, inInbox,
      pending?.contains(where: { $0.message.id == head.message.id }) != true
    else { return }
    pending?.append(
      Pending(
        id: UUID(), owner: head.owner, message: head.message,
        action: .init(.unread), quiet: true))
  }
}

extension IMAPState {
  /// As for Gmail's and Microsoft's queue.
  mutating func abandonRule(after head: Intent) {
    pending?.removeAll { $0.rule != nil && $0.message.id == head.message.id }
    guard head.rule?.read == true,
      pending?.contains(where: { $0.message.id == head.message.id }) != true
    else { return }
    pending?.append(
      Intent(
        id: UUID().uuidString, action: .init(kind: .unread, destination: nil),
        message: head.message, attempts: 0, quiet: true, owner: head.owner))
  }
}
