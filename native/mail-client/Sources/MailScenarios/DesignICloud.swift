import Foundation
import MailDomain

/// The Personal Profile's iCloud mailbox in the Mac design frames: an IMAP server with an Inbox,
/// Family and Trash that accepts moved messages and serves its own messages' sources, so they can
/// move to Gmail. Kept in memory; only the provider is simulated.
public actor DesignICloud: IMAPTransport, GmailHistoryStore, IMAPBodyStore, MessageSource {
  public nonisolated let scope: MailboxScope
  public nonisolated let isIMAP = true
  public nonisolated let imapChoices: [String: String] = [:]
  public nonisolated let address = "mara.novak@icloud.com"
  private var document: String?
  private var revision = 0
  private var segments = [String: String]()
  private var next: UInt32
  private let start: Double
  private let interrupted: Bool
  private let filed: Bool
  private var refused = false

  /// An interrupted Inbox also holds a read message whose move to Family lost its reply. A filed
  /// message is already in Family on the server.
  public init(trace: PilotTrace, interrupted: Bool = false, filed: Bool = false) {
    self.interrupted = interrupted
    self.filed = filed
    next = interrupted ? 5 : 4
    scope = MailboxScope(
      account: MacInboxFixture.personal.scope.account.id, connection: "icloud", epoch: "1",
      generation: "1", profile: "personal")
    // Older than the Gmail rows the frames show, so they sit below the visible list.
    start = Double(trace.start) - 21 * 86_400_000
  }

  private var inbox: [[String: Any]] {
    var examples = [
      ("Mum", "mum@example.test", "Family dinner on Sunday"),
      ("Lukas Brandt", "lukas@example.test", "Prints from the wedding"),
      ("Jonas Weber", "jonas@example.test", "Lisbon train tickets"),
    ]
    if interrupted { examples.append(("Camp Office", "camp@example.test", "Summer camp forms")) }
    return examples.enumerated().map { index, item in
      [
        "uid": index + 1, "flags": flags(index + 1), "received": start - Double(index) * 3_600_000,
        "sender": item.0, "address": item.1, "subject": item.2,
        "recipients": [address], "messageId": "<icloud\(index + 1)@example.test>",
      ]
    }
  }

  private func rows(_ folder: String) -> [[String: Any]] {
    if folder == "INBOX" { return inbox }
    guard filed, folder == "Family" else { return [] }
    return [
      [
        "uid": 1, "flags": [String](), "received": start, "sender": "Mum",
        "address": "mum@example.test", "subject": "Photos from the garden",
        "recipients": [address], "messageId": "<family1@example.test>",
      ]
    ]
  }

  private func flags(_ uid: Int) -> [String] { interrupted && uid == 4 ? ["\\Seen"] : [] }

  /// The document a worker saves before its first refresh, with the interrupted move.
  public func seed() throws -> String {
    var document: [String: Any] = ["version": 1, "folders": [Any](), "mailboxes": [Any]()]
    guard interrupted, let row = inbox.last, let uid = row["uid"] as? Int,
      let received = row["received"] as? Double
    else { return try json(document) }
    var message = row.filter { ["uid", "sender", "address", "subject"].contains($0.key) }
    message["id"] = "1.\(uid).INBOX"
    message["folder"] = "INBOX"
    message["uidValidity"] = 1
    message["preview"] = ""
    message["receivedAt"] = Date(timeIntervalSince1970: received / 1000)
      .ISO8601Format(.init(includingFractionalSeconds: true))
    message["unread"] = false
    // One attempt without a copy receipt: the worker cannot tell where the message is.
    let move: [String: Any] = [
      "id": UUID().uuidString, "owner": MacRecoveryFixture.owner(scope), "message": message,
      "action": ["kind": "move", "destination": "Family"], "attempts": 1,
    ]
    document["pending"] = [move]
    return try json(document)
  }

  public func read() -> MailboxDocument {
    MailboxDocument(
      revision: .init(scope: scope, number: revision), document: document, cacheOnly: false)
  }

  public func commit(document: String, expectedRevision: MailboxRevision) throws(MailboxFailure)
    -> MailboxRevision
  {
    guard expectedRevision == read().revision else { throw .conflict }
    revision += 1
    self.document = document
    return .init(scope: scope, number: revision)
  }

  public func segment(_ name: String) throws(MailboxFailure) -> String {
    guard let file = segments[name] else { throw .unavailable }
    return file
  }

  public func commit(
    document: String, expectedRevision: MailboxRevision, segments: [String: String],
    keep: Set<String>
  ) throws(MailboxFailure) -> MailboxRevision {
    let next = try commit(document: document, expectedRevision: expectedRevision)
    self.segments.merge(segments) { _, value in value }
    self.segments = self.segments.filter { keep.contains($0.key) }
    return next
  }

  /// The server no longer accepts the password.
  public func refuse() { refused = true }

  public func closeIMAP(_ session: IMAPSession.ID) {}

  public func source() -> any MessageSource { self }
  public func validate() {}

  public func read(_ message: IMAPMessageID) throws(MailboxFailure) -> MIMEInput {
    guard message.scope == scope,
      let row = rows(message.folder).first(where: { $0["uid"] as? Int == Int(message.uid) }),
      let id = row["messageId"] as? String, let subject = row["subject"] as? String
    else { throw .unavailable }
    let bytes = Data(
      "Message-ID: \(id)\r\nFrom: \(row["address"] ?? "")\r\nSubject: \(subject)\r\n\r\n\r\n".utf8)
    do { return try MIMEInput(message: message, bytes: bytes) } catch { throw .unavailable }
  }

  public func save(name: String, bytes: Data, message: String, protecting: Set<String>)
    throws(MailboxFailure) -> String
  { throw .unavailable }

  public func discard(_ file: String) {}

  public func imap(_ request: IMAPRequest, session: IMAPSession.ID?) async throws -> Data {
    func json(_ value: [String: Any]) throws -> Data {
      try JSONSerialization.data(withJSONObject: value)
    }
    guard !refused else { throw MailboxFailure.authorizationRequired }
    switch request {
    case .open: return try json(["session": UUID().uuidString])
    case .capabilities: return try json(["capabilities": ["MOVE", "UIDPLUS"]])
    case .list:
      return try json([
        "folders": [
          ["name": "INBOX", "attributes": []], ["name": "Family", "attributes": []],
          ["name": "Deleted Messages", "attributes": ["\\Trash"]],
        ],
        "skippable": [],
      ])
    case .examine(let folder), .select(let folder):
      return try json(["uidValidity": 1, "uidNext": next, "messages": rows(folder).count])
    case .newest, .from: return try json(["messages": inbox])
    case .envelopes(let uids):
      let listed = inbox.filter { ($0["uid"] as? Int).map { uids.contains(UInt32($0)) } == true }
      return try json(["messages": listed])
    case .flags(let uids):
      return try json(["flags": uids.map { ["uid": $0, "flags": flags(Int($0))] }])
    case .history(let folder, _, _, _):
      let found = rows(folder)
      return try json([
        "uidValidity": 1, "uidNext": next, "total": found.count, "messages": found, "below": 0,
        "present": [],
      ])
    // As in ServerMail, one mailbox's search fails while the other is still searched.
    case .search(_, let text, _, _)
    where ["tram", "ferry"].contains(where: text.localizedCaseInsensitiveContains):
      throw MailboxFailure.unavailable
    case .search, .sent: return try json(["uidValidity": 1, "uids": [UInt32](), "total": 0])
    case .append:
      next += 1
      return try json(["uidValidity": 1, "uid": next - 1])
    case .idle:
      try await Task.sleep(for: .seconds(600))
      throw MailboxFailure.unavailable
    case .receipt, .move, .copy, .mark, .expunge: return try json([:])
    }
  }
}
