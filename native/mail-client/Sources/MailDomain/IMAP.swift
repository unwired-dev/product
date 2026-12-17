import Foundation

// Requests are scoped to one registered mailbox. Only the vault sees the credentials.
public enum IMAPRequest: Sendable {
  case open, capabilities, list
  case examine(String), select(String)
  case newest(count: Int, total: Int), from(UInt32), envelopes([UInt32]), flags([UInt32])
  case search(String, text: String, fields: [(key: String, value: String)]), sent(
    String, messageID: String)
  case idle(String, seconds: Int)
  case mark(UInt32, flag: Flag, set: Bool)
  case move(UInt32, to: String, intent: String), copy(UInt32, to: String, intent: String), expunge(
    UInt32)
  case receipt(String)
  case history(String, above: UInt32, below: UInt32?, known: [UInt32])

  public enum Flag: String, Sendable { case seen, flagged, deleted }
}

public protocol IMAPTransport: MailboxStore {
  var isIMAP: Bool { get }
  var imapChoices: [String: String] { get }
  func imap(_ request: IMAPRequest, session: String) async throws -> Data
  func closeIMAP(_ session: String) async
}

public enum IMAPFailure: Error { case missingFolder, rejected }

public protocol IMAPBodyStore: IMAPTransport {
  func source() async throws -> any MessageSource
}
