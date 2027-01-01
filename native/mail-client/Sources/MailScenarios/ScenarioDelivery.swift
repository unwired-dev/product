import Foundation
import MailDomain

/// The approved Outbox frames on iPhone and iPad (1361:304702 and 1361:248657). Nothing leaves the
/// process.
extension ScenarioDrafts: UnsubscribeOperations, SMTPDelivery {
  /// The Mac frames' three messages, sent from this account's Gmail mailbox.
  public func outbox() async throws -> [Draft] {
    try await MacInboxFixture.outbox(self).map {
      var draft = $0
      draft.connection = .init(stringLiteral: MobileMailbox.gmail.rawValue)
      draft.from = MobileMailbox.gmail.address
      return draft
    }
  }

  public var isCurrent: Bool { true }
  public func assignment(_ connection: MailboxScope.Connection.ID) throws -> String {
    try profile(connection)
  }

  public func receivingAddress(_ scope: MailboxScope) throws -> String {
    guard let mailbox = try sender(scope.connection.id) else { throw DraftFailure.stale }
    return mailbox.address
  }

  public func sender(_ connection: MailboxScope.Connection.ID) throws -> DeliveryMailbox? {
    guard let scope = senders.first(where: { $0.scope.connection.id == connection })?.scope,
      let epoch = scope.connection.epoch,
      let mailbox = MobileMailbox(rawValue: connection.rawValue)
    else { return nil }
    return DeliveryMailbox(
      connection: connection, address: mailbox.address, epoch: epoch,
      generation: scope.generation, provider: mailbox == .icloud ? .imap : .gmail,
      access: .verified)
  }

  /// SMTP allows at most 64 characters before the `@`.
  public func carries(_ address: String) -> Bool { address.prefix { $0 != "@" }.count <= 64 }
  public func aliases(_ mailbox: DeliveryMailbox) -> [String] { [] }
  public func rememberAliases(_ current: [String], for mailbox: DeliveryMailbox) -> [String] {
    current
  }
  public func verify(_ mailbox: DeliveryMailbox) throws { throw DraftFailure.unavailable }
  public func claim(_ id: Draft.ID, from mailbox: DeliveryMailbox) throws -> Bool {
    try sender(mailbox.connection) == mailbox
  }

  public func submit(
    _ message: FrozenMessage, prepared: String?, from mailbox: DeliveryMailbox,
    permitted: @escaping @MainActor () -> Bool
  ) -> Submission {
    guard permitted(), (try? sender(mailbox.connection)) == mailbox else { return .unavailable }
    // A recipient's domain chooses the answer, as in the Mac pilot.
    let headers = message.segments.first?.text ?? ""
    if headers.contains("@too-large.example") { return .tooLarge }
    if headers.contains("@unknown.example") { return .unknown }
    if headers.contains("@offline.example") { return .unavailable }
    return .response(GmailReply(status: 200, body: #"{"id":"\#(UUID().uuidString)"}"#))
  }

  /// An invitation response's choice picks the mail server's answer: it takes Accept, never confirms
  /// Maybe and refuses Decline.
  public func smtp(
    _ message: FrozenMessage, recipients: [String], from mailbox: DeliveryMailbox,
    permitted: @escaping @MainActor () -> Bool
  ) async -> Submission {
    // Long enough to see the response being sent.
    try? await Task.sleep(for: .seconds(2))
    guard permitted() else { return .unavailable }
    // Each part of the message is Base64 text after its headers, and calendar lines are folded.
    let answers = message.segments.compactMap(\.text).joined().split(separator: "\r\n\r\n")
      .compactMap { part in
        let lines = part.split(separator: "\r\n").prefix { !$0.hasPrefix("--") }
        return Data(base64Encoded: lines.joined()).map { String(decoding: $0, as: UTF8.self) }
      }.joined().replacing("\r\n ", with: "")
    if answers.contains("PARTSTAT=TENTATIVE") { return .unknown }
    let refused = answers.contains("PARTSTAT=DECLINED")
    return .response(GmailReply(status: refused ? 400 : 200, body: ""))
  }
  public func imap(_ mailbox: DeliveryMailbox) throws -> any IMAPTransport {
    guard let store = senders.first(where: { $0.scope.connection.id == mailbox.connection }) else {
      throw DraftFailure.stale
    }
    return SentFolder(mailbox: store)
  }
  public func append(
    _ message: FrozenMessage, folder: String, session: IMAPSession.ID,
    from mailbox: DeliveryMailbox, permitted: @escaping @MainActor () -> Bool
  ) {}

  public func requests() -> (revision: Int, document: String?) { (0, nil) }
  public func saveRequests(_ document: String, expected: Int) {}
  public func oneClick(_ url: URL, scope: MailboxScope) -> UnsubscribeOutcome { .failed }

  public func prepare(
    _ message: FrozenMessage, messageId: String, files: [GraphDraftFile],
    from mailbox: DeliveryMailbox
  ) -> Submission { .unavailable }
  public func discard(_ messageId: String, from mailbox: DeliveryMailbox) throws -> Bool {
    throw DraftFailure.unavailable
  }
  public func graphSent(_ mailbox: DeliveryMailbox, url: String) throws -> GmailReply {
    throw DraftFailure.unavailable
  }
  public func sent(_ mailbox: DeliveryMailbox, message: String?) throws -> GmailReply {
    throw DraftFailure.unavailable
  }
}

extension Draft {
  /// A synthetic message. Its recipient's domain chooses the pilot provider's answer.
  public static func scenario(
    _ subject: String, uncertain: Bool, from address: String, of connection: String
  ) -> Draft {
    var draft = Draft(
      connection: .init(stringLiteral: connection), from: address,
      updatedAt: Date.now.timeIntervalSince1970 * 1000)
    draft.to = [.init(uncertain ? "ana@unknown.example" : "ana@offline.example", name: nil)]
    draft.subject = subject
    return draft
  }
}

/// A mail server with an empty Sent folder, so it confirms no response whose delivery is unknown.
private actor SentFolder: IMAPTransport {
  private let mailbox: any MailboxStore
  nonisolated var scope: MailboxScope { mailbox.scope }
  nonisolated let isIMAP = true
  nonisolated let imapChoices: [String: String] = [:]

  init(mailbox: any MailboxStore) { self.mailbox = mailbox }

  func read() async throws(MailboxFailure) -> MailboxDocument { try await mailbox.read() }
  func commit(document: String, expectedRevision: MailboxRevision) async throws(MailboxFailure)
    -> MailboxRevision
  { try await mailbox.commit(document: document, expectedRevision: expectedRevision) }
  func closeIMAP(_ session: IMAPSession.ID) {}

  func imap(_ request: IMAPRequest, session: IMAPSession.ID?) throws -> Data {
    let reply: [String: Any] =
      switch request {
      case .open: ["session": UUID().uuidString]
      case .capabilities: ["capabilities": [String]()]
      case .list:
        [
          "folders": [["name": "Sent Messages", "attributes": ["\\Sent"]]], "skippable": [String](),
        ]
      case .sent: ["uidValidity": 1, "uids": [Int](), "total": 0]
      default: throw MailboxFailure.unavailable
      }
    return try JSONSerialization.data(withJSONObject: reply)
  }
}
