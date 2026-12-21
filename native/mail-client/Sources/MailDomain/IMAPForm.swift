import Foundation

/// What a person has entered for a manual IMAP connection. Until they change a server
/// setting, the servers follow the address.
public struct IMAPForm: Sendable, Equatable {
  public struct Servers: Sendable, Equatable {
    public var host = "", port = "993", username = ""
    public var smtpHost = "", smtpPort = "465", smtpUsername = ""
    /// Chosen by the person. Until then, implicit TLS on 465 and STARTTLS on any other port.
    public var startTLS: Bool?
    public init() {}
  }

  public private(set) var address = ""
  public var password = "", smtpPassword = ""
  public private(set) var servers = Servers()
  /// iCloud Mail keeps Apple's servers for every address, including a custom domain.
  private let icloud: Bool
  private var edited = false
  private var found: Servers?
  private var foundAt = ""

  public init(icloud: Bool = false) { self.icloud = icloud }

  public var startTLS: Bool { servers.startTLS ?? (Self.trim(servers.smtpPort) != "465") }

  /// The domain whose known servers the form still holds.
  public var foundDomain: String? { found == servers ? foundAt : nil }

  public mutating func enter(address: String) {
    guard address != self.address else { return }
    self.address = address
    guard !edited else { return }
    foundAt = domain
    found = Self.catalog[icloud ? "icloud.com" : domain].map { incoming, outgoing in
      var value = Servers()
      value.host = incoming
      value.smtpHost = outgoing
      value.username = Self.trim(address)
      if incoming == "imap.mail.me.com" {
        value.username = String(Self.trim(address).prefix { $0 != "@" })
        value.smtpUsername = Self.trim(address)
        value.smtpPort = "587"
      }
      return value
    }
    servers = found ?? .init()
  }

  public mutating func edit<Value: Equatable>(
    _ field: WritableKeyPath<Servers, Value>, _ value: Value
  ) {
    guard servers[keyPath: field] != value else { return }
    edited = true
    servers[keyPath: field] = value
  }

  /// The domain to look up in DNS, unless the catalog or the person supplies its servers.
  public var lookup: String? {
    !edited && found == nil && Self.host(domain) != nil && Self.sendable(Self.trim(address))
      ? domain : nil
  }

  /// Keeps an answer only while the form still asks for that domain.
  public mutating func discovered(
    _ domain: String, host: String, port: Int, smtpHost: String, smtpPort: Int, implicitTLS: Bool
  ) {
    guard lookup == domain else { return }
    var value = Servers()
    value.host = host
    value.port = String(port)
    value.username = Self.trim(address)
    value.smtpHost = smtpHost
    value.smtpPort = String(smtpPort)
    // Some domains list implicit TLS on 465 as submission, so that port decides.
    if implicitTLS { value.startTLS = false }
    found = value
    foundAt = domain
    servers = value
  }

  /// The endpoints to connect to, or nil while a field is missing or malformed. The vault
  /// validates them again.
  public var setup: IMAPSetup? {
    guard Self.sendable(Self.trim(address)), !password.isEmpty,
      let host = Self.host(servers.host), let port = Self.port(servers.port),
      let smtpHost = Self.host(servers.smtpHost), let smtpPort = Self.port(servers.smtpPort)
    else { return nil }
    return .init(
      address: address, host: host, port: port, username: servers.username,
      smtpHost: smtpHost, smtpPort: smtpPort, startTLS: startTLS,
      smtpUsername: servers.smtpUsername)
  }

  private var domain: String {
    let parts = Self.trim(address).split(separator: "@", omittingEmptySubsequences: false)
    return parts.count == 2 ? parts[1].lowercased() : ""
  }

  private static func trim(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  // The dot-atom address the vault and TypeScript's sendableAddress accept.
  package static func sendable(_ address: String) -> Bool {
    address.utf8.count <= 320
      && address.wholeMatch(
        of:
          #/[A-Za-z0-9_!#$%&'*+/=?^`{|}~\-]+(?:\.[A-Za-z0-9_!#$%&'*+/=?^`{|}~\-]+)*@[A-Za-z0-9_!#$%&'*+/=?^`{|}~\-]+(?:\.[A-Za-z0-9_!#$%&'*+/=?^`{|}~\-]+)*/#
      ) != nil
  }

  private static func port(_ value: String) -> Int? {
    Int(trim(value)).flatMap { (1...65_535).contains($0) ? $0 : nil }
  }

  private static func host(_ value: String) -> String? {
    let name = trim(value).lowercased()
    let label = /[\da-z](?:[\da-z-]{0,61}[\da-z])?(?:\.[\da-z](?:[\da-z-]{0,61}[\da-z])?)+/
    return name.wholeMatch(of: label) == nil ? nil : name
  }

  // Reviewed endpoints from docs/imap-mailboxes.md.
  private static let catalog: [String: (String, String)] = {
    let providers: [([String], String, String)] = [
      (["icloud.com", "me.com", "mac.com"], "imap.mail.me.com", "smtp.mail.me.com"),
      (["fastmail.com", "fastmail.fm"], "imap.fastmail.com", "smtp.fastmail.com"),
      (
        ["yahoo.com", "ymail.com", "rocketmail.com", "yahoo.co.uk", "yahoo.de", "yahoo.fr"],
        "imap.mail.yahoo.com", "smtp.mail.yahoo.com"
      ),
      (["aol.com"], "imap.aol.com", "smtp.aol.com"),
      (["gmx.com"], "imap.gmx.com", "mail.gmx.com"),
      (["gmx.net", "gmx.de", "gmx.at", "gmx.ch"], "imap.gmx.net", "mail.gmx.net"),
      (["web.de"], "imap.web.de", "smtp.web.de"),
      (["mail.com"], "imap.mail.com", "smtp.mail.com"),
      (["seznam.cz", "email.cz", "post.cz"], "imap.seznam.cz", "smtp.seznam.cz"),
    ]
    return Dictionary(
      uniqueKeysWithValues: providers.flatMap { domains, incoming, outgoing in
        domains.map { ($0, (incoming, outgoing)) }
      })
  }()
}
