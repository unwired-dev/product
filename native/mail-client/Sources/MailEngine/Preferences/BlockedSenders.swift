import Foundation
import MailDomain

extension PreferenceStore {
  public enum Block: Equatable {
    case address(String)
    case domain(String, subdomains: Bool, exempt: [String])
  }

  public func blocks(profile: String) async throws -> [Block] {
    try vault.beginPreferences(account: account, profile: profile)
    defer { vault.endPreferences() }
    let local = try await vault.open(.blocked, account: account)
    return try BlockedSenders(local.document, profile: profile).rules
  }

  public func setBlocked(_ blocked: Bool, sender: Block, profile: String) async throws {
    try vault.beginPreferences(account: account, profile: profile)
    defer { vault.endPreferences() }
    let local = try await vault.open(.blocked, account: account)
    var rules = try BlockedSenders(local.document, profile: profile)
    guard try rules.set(blocked, sender: sender, at: now()) else { return }
    try await vault.save(
      .blocked, account: account, revision: local.revision, document: rules.encoded())
  }

  public func isBlocked(_ address: String, profile: String) async throws -> Bool {
    guard let address = try? BlockedSenders.normalize(address, domain: false) else { return false }
    let host = address.split(separator: "@").last.map(String.init)
    return try await blocks(profile: profile).contains { rule in
      switch rule {
      case .address(let sender): sender == address
      case .domain(let domain, let children, let exempt):
        (host == domain || (children && host?.hasSuffix("." + domain) == true))
          && !exempt.contains(address)
      }
    }
  }
}

struct BlockedSenders: ProfileRecord {
  private struct Entry: Codable {
    let profile: String
    let address, domain: String?
    var blockedAt, unblockedAt: Double?
    var moved: Int?
    var subdomains: Bool?
    var exempt: [String]?
  }

  private struct Receipt: Codable {
    let connection: MailboxScope.Connection.ID
    let address, receivedAt: String
  }

  private struct Document: Codable {
    var senders: [Entry] = []
    var unblocked, domains, unblockedDomains: [Entry]?
    var receipts: [Receipt]?
  }

  private struct Change: Codable, Equatable {
    let address, domain: String?
    var blocked: Bool
    var at: Double
    var subdomains: Bool?
    var exempt: [String]?

    var key: String { address ?? domain ?? "" }
    var tie: String { "\(subdomains == true) " + (exempt ?? []).joined(separator: " ") }

    func replaces(_ old: Change) -> Bool {
      at > old.at || (at == old.at && (!blocked || (old.blocked && tie > old.tie)))
    }
  }

  private struct Record: Codable {
    let profile: String
    let changes: [Change]
    let domains: [Change]?
  }

  private var document: Document
  private let profile: String
  private var changes = [String: Change]()
  private var counts = [String: Int]()

  static func normalize(_ input: String, domain: Bool) throws -> String {
    var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if domain && raw.hasPrefix("@") { raw.removeFirst() }
    let value = raw.lowercased()
    let atom = #"[\p{L}\p{N}!#$%&'*+/=?^_`{|}~-]+"#
    let host =
      #"(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+(?:[a-z]{2,63}|xn--[a-z0-9-]{0,58}[a-z0-9])"#
    let pattern = domain ? host : atom + "(?:\\." + atom + ")*@" + host
    guard value.utf16.count <= (domain ? 253 : 254),
      raw.split(separator: "@").last?.utf8.allSatisfy({ $0 < 128 }) == true,
      value.range(of: "^" + pattern + "$", options: .regularExpression) != nil
    else { throw SyncFailure.rejected }
    return value
  }

  init(_ text: String?, profile: String) throws {
    self.profile = profile
    document =
      try text.map { try JSONDecoder().decode(Document.self, from: Data($0.utf8)) } ?? Document()
    for entry in document.senders + (document.domains ?? []) + (document.unblocked ?? [])
      + (document.unblockedDomains ?? [])
    where entry.profile == profile {
      guard let at = entry.blockedAt ?? entry.unblockedAt else { throw SyncFailure.rejected }
      let change = Change(
        address: entry.address, domain: entry.domain, blocked: entry.blockedAt != nil,
        at: at, subdomains: entry.subdomains, exempt: entry.exempt)
      try adopt(change, domain: entry.domain != nil)
      counts[change.key] = entry.moved
    }
  }

  var rules: [PreferenceStore.Block] {
    changes.values.filter(\.blocked).sorted { $0.key < $1.key }.map {
      if let address = $0.address { return .address(address) }
      return .domain($0.key, subdomains: $0.subdomains == true, exempt: $0.exempt ?? [])
    }
  }

  mutating func set(_ blocked: Bool, sender: PreferenceStore.Block, at: Double) throws -> Bool {
    var change: Change
    switch sender {
    case .address(let address):
      change = Change(
        address: try Self.normalize(address, domain: false), domain: nil, blocked: blocked, at: at)
    case .domain(let domain, let children, let exempt):
      let host = try Self.normalize(domain, domain: true)
      let addresses = try Set(exempt.map { try Self.normalize($0, domain: false) })
      change = Change(
        address: nil, domain: host, blocked: blocked, at: at,
        subdomains: blocked ? children : nil, exempt: blocked ? addresses.sorted() : nil)
    }
    if let old = changes[change.key] {
      if blocked == old.blocked && (!blocked || change.tie == old.tie) { return false }
      change.at = max(old.at + 1, at)
    } else if !blocked {
      return false
    }
    try adopt(change, domain: change.domain != nil)
    return true
  }

  private mutating func adopt(_ change: Change, domain: Bool) throws {
    guard (change.address == nil) == domain, (change.domain != nil) == domain,
      try Self.normalize(change.key, domain: domain) == change.key,
      try (change.exempt ?? []).allSatisfy({ try Self.normalize($0, domain: false) == $0 })
    else { throw SyncFailure.rejected }
    if let old = changes[change.key], !change.replaces(old) { return }
    changes[change.key] = change
    counts[change.key] = 0
  }

  mutating func merge(_ text: String?) throws -> String? {
    let record = try text.map { try JSONDecoder().decode(Record.self, from: Data($0.utf8)) }
    guard record == nil || record?.profile == profile else { throw SyncFailure.changed }
    for change in record?.changes ?? [] { try adopt(change, domain: false) }
    for change in record?.domains ?? [] { try adopt(change, domain: true) }
    let all = changes.values.sorted { $0.key < $1.key }
    let senders = all.filter { $0.address != nil }
    let domains = all.filter { $0.domain != nil }
    guard senders != (record?.changes ?? []) || domains != (record?.domains ?? []) else {
      return nil
    }
    let next = Record(profile: profile, changes: senders, domains: domains.isEmpty ? nil : domains)
    return String(decoding: try JSONEncoder().encode(next), as: UTF8.self)
  }

  func encoded() throws -> String {
    var next = document
    func entries(_ existing: [Entry]?, domain: Bool, blocked: Bool) -> [Entry] {
      (existing ?? []).filter { $0.profile != profile }
        + changes.values.sorted { $0.key < $1.key }
        .filter { ($0.domain != nil) == domain && $0.blocked == blocked }
        .map {
          Entry(
            profile: profile, address: $0.address, domain: $0.domain,
            blockedAt: blocked ? $0.at : nil, unblockedAt: blocked ? nil : $0.at,
            moved: blocked ? counts[$0.key] ?? 0 : nil,
            subdomains: domain && blocked ? $0.subdomains ?? false : nil,
            exempt: domain && blocked ? $0.exempt ?? [] : nil)
        }
    }
    next.senders = entries(next.senders, domain: false, blocked: true)
    next.domains = entries(next.domains, domain: true, blocked: true)
    next.unblocked = entries(next.unblocked, domain: false, blocked: false)
    next.unblockedDomains = entries(next.unblockedDomains, domain: true, blocked: false)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return String(decoding: try encoder.encode(next), as: UTF8.self)
  }
}
