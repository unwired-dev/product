import CryptoKit
import Foundation
import MailDomain

/// An explicit rule of one Profile. Its devices run it on mail that arrives in the Inbox.
public struct MailRule: Codable, Hashable, Identifiable, Sendable {
  public struct Condition: Codable, Hashable, Sendable {
    public enum Field: String, CaseIterable, Codable, Sendable { case from, to, subject, list }
    public enum Match: String, CaseIterable, Codable, Sendable { case contains, begins, equals }
    public var field: Field
    public var match: Match
    public var value: String

    public init(field: Field = .from, match: Match = .contains, value: String = "") {
      self.field = field
      self.match = match
      self.value = value
    }

    var text: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// People match by address only, because anyone can choose a display name. A reader keeps a
    /// From header that it cannot split whole, so text with more than one address never matches.
    func accepts(_ message: InboxMessage, oneSender: Bool) -> Bool {
      guard !text.isEmpty else { return false }
      return switch field {
      case .from: oneSender && MailRule.isAddress(message.address) && matches(message.address)
      case .to: message.addressees?.compactMap(MailRule.address).contains(where: matches) == true
      case .subject: matches(message.subject)
      case .list: matches(message.list ?? "")
      }
    }

    private func matches(_ found: String) -> Bool {
      switch match {
      case .contains: found.range(of: text, options: .caseInsensitive) != nil
      case .begins: found.range(of: text, options: [.caseInsensitive, .anchored]) != nil
      case .equals: found.compare(text, options: .caseInsensitive) == .orderedSame
      }
    }
  }

  /// A folder or label is named, because its identifier differs between mailboxes.
  public enum Action: Codable, Hashable, Sendable {
    case move(to: String), label(String), archive, read
  }

  /// One connection of a mailbox. Connecting the same address again makes another, which a rule for
  /// the removed one leaves alone.
  public struct Mailbox: Codable, Hashable, Sendable {
    let connection: String
    let epoch: String

    public init(_ scope: MailboxScope) {
      connection = scope.connection.id.rawValue
      epoch = scope.connection.epoch ?? "legacy"
    }

    init(_ owner: MailboxOwner) {
      connection = owner.connection.rawValue
      epoch = owner.epoch ?? "legacy"
    }
  }

  public internal(set) var id: UUID
  public var name = ""
  public var enabled = true
  /// Nil applies the rule to every mailbox of the Profile.
  public var mailbox: Mailbox?
  /// Whether every condition must match, and not only one.
  public var all = false
  public var conditions = [Condition()]
  public var actions = [Action]()

  public init(id: UUID = UUID()) { self.id = id }

  public var valid: Bool {
    !name.allSatisfy(\.isWhitespace) && !conditions.isEmpty && !actions.isEmpty
      && conditions.allSatisfy { !$0.text.isEmpty }
      && actions.allSatisfy { $0 != .move(to: "") && $0 != .label("") }
  }

  /// Servers and senders quote a part before the @ that has odd dots, which a person types without
  /// the quotes.
  static func address(_ text: String) -> String? {
    // A combining mark makes one character with the @ or quote before it, so match scalars.
    let quoted = #/^"((?:\\.|[^"\\])*+)"@/#.matchingSemantics(.unicodeScalar)
    let plain = text.replacing(quoted) {
      $0.1.replacing(#/\\(.)/#.matchingSemantics(.unicodeScalar)) { $0.1 } + "@"
    }
    // Other quoted parts are refused, because a sender can put another address in one, such as
    // "pat@example.org"@example.net. Providers do deliver mail with odd dots before the @.
    let whole = plain.wholeMatch(
      of:
        #/
        [^\s\p{Cc},;:<>"@()\[\]\\]+ @
        (?: [^\s\p{Cc},;:<>"@()\[\]\\.]+ (?: \. [^\s\p{Cc},;:<>"@()\[\]\\.]+ )*
          | \[ [^\s\p{Cc},;<>"@()\[\]\\]+ \] )
      /#.matchingSemantics(.unicodeScalar))
    return whole == nil ? nil : plain
  }

  static func isAddress(_ text: String) -> Bool {
    text.wholeMatch(of: #/[^\s,;:<>"@]+@[^\s,;:<>"@]+/#) != nil
  }

  /// `oneSender` is false for mail whose reader kept only the first of several senders.
  func accepts(_ message: InboxMessage, in mailbox: Mailbox, oneSender: Bool = true) -> Bool {
    guard enabled, valid, self.mailbox == nil || self.mailbox == mailbox else { return false }
    return all
      ? conditions.allSatisfy { $0.accepts(message, oneSender: oneSender) }
      : conditions.contains { $0.accepts(message, oneSender: oneSender) }
  }
}

extension PreferenceStore {
  /// The Profile's rules in the order they run.
  public func rules(profile: String) async throws -> [MailRule] {
    try await vault.acquirePreferences(account: account, profile: profile)
    defer { vault.endPreferences() }
    return try MailRules(await vault.open(.rules, account: account).document, profile: profile)
      .rules
  }

  /// The rules as the Profile's devices last agreed on them. Rules change mail without asking, so
  /// they never run while this device cannot tell whether another one turned them off or added the
  /// first. New mail shows once this ends, so it fails after `limit`, whatever it then waits for.
  public func currentRules(profile: String, within limit: Duration = .seconds(3)) async throws
    -> [MailRule]
  {
    let (answers, answer) = AsyncThrowingStream.makeStream(of: [MailRule].self)
    // A task group would wait for a child that waits for the session gate.
    let work = Task {
      do {
        try await synchronize(.rules, profile: profile)
        answer.yield(try await rules(profile: profile))
      } catch { answer.finish(throwing: error) }
    }
    let timer = Task {
      try await Task.sleep(for: limit)
      answer.finish(throwing: SyncFailure.rejected)
    }
    defer {
      work.cancel()
      timer.cancel()
    }
    for try await rules in answers { return rules }
    throw CancellationError()
  }

  /// Saves an edit of `original`, or adds a new rule after the others. Whether the rule is on stays
  /// as it is. Throws if the rule was deleted meanwhile.
  public func save(_ rule: MailRule, over original: MailRule? = nil, profile: String) async throws {
    guard rule.valid else { throw SyncFailure.rejected }
    try await editRules(profile) { try $0.set(rule, over: original, at: now()) }
  }

  public func setRule(_ id: MailRule.ID, enabled: Bool, profile: String) async throws {
    try await editRules(profile) { $0.turn(id, on: enabled, at: now()) }
  }

  public func removeRule(_ id: MailRule.ID, profile: String) async throws {
    try await editRules(profile) { $0.remove(id, at: now()) }
  }

  /// Moves a rule one place, earlier or later.
  public func moveRule(_ id: MailRule.ID, earlier: Bool, profile: String) async throws {
    try await editRules(profile) { $0.move(id, earlier: earlier, at: now()) }
  }

  private func editRules(_ profile: String, _ edit: (inout MailRules) throws -> Void) async throws {
    try await vault.acquirePreferences(account: account, profile: profile)
    defer { vault.endPreferences() }
    let local = try await vault.open(.rules, account: account)
    var rules = try MailRules(local.document, profile: profile)
    try edit(&rules)
    let next = try rules.encoded()
    guard next != local.document else { return }
    try await vault.save(.rules, account: account, revision: local.revision, document: next)
  }
}

/// The Mail Rules document. Each rule merges alone, and so do its text, its place and whether it is
/// on, so that moving a rule never turns it back on.
struct MailRules: ProfileRecord {
  private struct Change: Codable, Equatable {
    let id: UUID
    // Nil once removed, for good. As text, a rule that only a newer app understands survives every
    // merge.
    var rule: String?
    var at: Double
    /// The versions of the text that this one was made from or has taken in, oldest first.
    var past: [Version]?
    var enabled = true
    var switched: Double
    var position, placed: Double

    /// Two devices can change a rule at the same time by their clocks, so the text is part of it.
    struct Version: Codable, Hashable {
      let at: Double
      let id: UUID
    }

    var version: Version {
      var hash = SHA256()
      hash.update(data: Data("\(id) \(at.bitPattern) \(rule ?? "")".utf8))
      let id = hash.finalize().withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
      return Version(at: at, id: id)
    }

    mutating func follow(_ versions: [Version]) {
      let seen = Set((past ?? []) + versions).subtracting([version])
      past =
        seen.isEmpty
        ? nil : seen.sorted { ($0.at, $0.id.uuidString) < ($1.at, $1.id.uuidString) }.suffix(50)
    }

    private func precedes(_ next: Change) -> Bool {
      (rule == nil ? 1 : 0, at, rule ?? "") < (next.rule == nil ? 1 : 0, next.at, next.rule ?? "")
    }

    /// The merged rule, and a copy of the text that lost if neither device had seen the other's.
    func merged(with other: Change) -> [Change] {
      let (old, new) = precedes(other) ? (self, other) : (other, self)
      var next = new
      next.follow((old.past ?? []) + [old.version])
      let switching = (old.switched, old.enabled ? 0 : 1) > (new.switched, new.enabled ? 0 : 1)
      if switching { (next.enabled, next.switched) = (old.enabled, old.switched) }
      if (old.placed, old.position) > (new.placed, new.position) {
        (next.position, next.placed) = (old.position, old.placed)
      }
      guard let lost = old.rule, lost != new.rule, new.past?.contains(old.version) != true else {
        return [next]
      }
      // Every device gives the copy the same ID. It is off, so it changes no mail until the person
      // has compared the two.
      return [
        next,
        Change(
          id: old.version.id, rule: lost, at: old.at, enabled: false, switched: 0,
          position: next.position, placed: 0),
      ]
    }
  }

  private struct Record: Codable {
    let profile: String
    let changes: [Change]
  }

  private struct Document: Codable { var profiles: [String: [Change]] = [:] }

  private var document: Document
  private let profile: String
  private var changes = [UUID: Change]()

  init(_ text: String?, profile: String) throws {
    self.profile = profile
    document =
      try text.map { try JSONDecoder().decode(Document.self, from: Data($0.utf8)) } ?? Document()
    for change in document.profiles[profile] ?? [] { adopt(change) }
  }

  private var ordered: [Change] {
    changes.values.filter { $0.rule != nil }
      .sorted { ($0.position, $0.id.uuidString) < ($1.position, $1.id.uuidString) }
  }

  private static func decode(_ change: Change) -> MailRule? {
    guard let text = change.rule,
      var rule = try? JSONDecoder().decode(MailRule.self, from: Data(text.utf8))
    else { return nil }
    rule.id = change.id
    rule.enabled = change.enabled
    return rule
  }

  /// A conflict copy keeps the text of the rule that it came from, with that rule's ID.
  private static func text(_ rule: MailRule, as written: String? = nil) throws -> String {
    var rule = rule
    if let written, let old = try? JSONDecoder().decode(MailRule.self, from: Data(written.utf8)) {
      rule.id = old.id
    }
    rule.enabled = true
    return String(decoding: try encoder.encode(rule), as: UTF8.self)
  }

  var rules: [MailRule] { ordered.compactMap(Self.decode) }

  private mutating func adopt(_ change: Change) {
    guard let old = changes[change.id] else {
      changes[change.id] = change
      return
    }
    guard old != change else { return }
    let merged = old.merged(with: change)
    changes[change.id] = merged[0]
    for copy in merged.dropFirst() { adopt(copy) }
  }

  // An edit here always follows the one it replaces, whatever the clocks say.
  mutating func set(_ rule: MailRule, over original: MailRule?, at: Double) throws {
    let text = try Self.text(rule, as: changes[rule.id]?.rule)
    guard var change = changes[rule.id] else {
      guard original == nil else { throw SyncFailure.changed }
      let last = ordered.last?.position ?? 0
      changes[rule.id] = Change(
        id: rule.id, rule: text, at: at, enabled: rule.enabled, switched: at, position: last + 1,
        placed: at)
      return
    }
    guard let current = change.rule else { throw SyncFailure.changed }
    guard current != text else { return }
    // Another device can have changed the rule while the editor was open.
    let seen = try original.map { try current == Self.text($0, as: current) } ?? true
    let replaced = change.version
    change.at = max(at, change.at + 1)
    change.rule = text
    if seen { change.follow([replaced]) }
    adopt(change)
  }

  mutating func turn(_ id: UUID, on: Bool, at: Double) {
    guard var change = changes[id], change.rule != nil, change.enabled != on else { return }
    change.enabled = on
    change.switched = max(at, change.switched + 1)
    changes[id] = change
  }

  mutating func remove(_ id: UUID, at: Double) {
    guard var change = changes[id], change.rule != nil else { return }
    let replaced = change.version
    change.at = max(at, change.at + 1)
    change.rule = nil
    change.follow([replaced])
    changes[id] = change
  }

  mutating func move(_ id: UUID, earlier: Bool, at: Double) {
    // A rule this app cannot show is passed over.
    let shown = rules.map(\.id)
    guard let index = shown.firstIndex(of: id), let moved = changes[id],
      shown.indices.contains(earlier ? index - 1 : index + 1)
    else { return }
    let passed = shown[earlier ? index - 1 : index + 1]
    var order = ordered.filter { $0.id != id }
    let place = (order.firstIndex { $0.id == passed } ?? 0) + (earlier ? 0 : 1)
    order.insert(moved, at: place)
    let before = place > 0 ? order[place - 1].position : nil
    let after = place + 1 < order.count ? order[place + 1].position : nil
    let low = before ?? (after ?? 0) - 2
    let high = after ?? low + 2
    let middle = (low + high) / 2
    if low < middle, middle < high {
      order = [moved]
      order[0].position = middle
    } else {
      // Two devices can have given rules the same place.
      for i in order.indices { order[i].position = Double(i + 1) }
    }
    for var change in order where change.position != changes[change.id]?.position {
      change.placed = max(at, change.placed + 1)
      changes[change.id] = change
    }
  }

  mutating func merge(_ text: String?) throws -> String? {
    let record = try text.map { try JSONDecoder().decode(Record.self, from: Data($0.utf8)) }
    guard record == nil || record?.profile == profile else { throw SyncFailure.changed }
    for change in record?.changes ?? [] { adopt(change) }
    let all = sorted
    guard all != record?.changes ?? [] else { return nil }
    return String(
      decoding: try Self.encoder.encode(Record(profile: profile, changes: all)), as: UTF8.self)
  }

  private var sorted: [Change] { changes.values.sorted { $0.id.uuidString < $1.id.uuidString } }

  func encoded() throws -> String {
    var next = document
    next.profiles[profile] = changes.isEmpty ? nil : sorted
    return String(decoding: try Self.encoder.encode(next), as: UTF8.self)
  }

  private static var encoder: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return encoder
  }
}
