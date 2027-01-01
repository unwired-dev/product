import Foundation
import MessageDocument

// The file format is the v1 wire model in mail-core's draft-model.ts.
public typealias DraftAsset = MessageAsset

public struct Draft: Codable, Equatable, Sendable {
  public struct Recipient: Codable, Equatable, Sendable {
    public var name: String?
    public var address: String
  }
  public struct Entries: Codable, Equatable, Sendable {
    public var to, cc, bcc: String?
  }
  public struct Response: Codable, Equatable, Sendable {
    public struct Thread: Codable, Equatable, Sendable {
      public let connection: MailboxScope.Connection.ID
      public let id: ProviderThread.ID
    }
    public enum Kind: String, Codable, Sendable { case reply, replyAll, forward }
    public let kind: Kind
    public let message: String
    public let thread: Thread?
    public let inReplyTo: String?
    public let references: [String]?

    var valid: Bool {
      guard !message.isEmpty else { return false }
      if kind == .forward { return thread == nil && inReplyTo == nil && references == nil }
      return inReplyTo != "" && references?.contains("") == false
    }
  }

  public typealias Span = MessageSpan
  public typealias Block = MessageBlock

  public enum SignatureEdit: String, Codable, Sendable { case unedited, edited, kept }
  public typealias ID = Identifier<Draft>
  public package(set) var id: ID
  public var connection: MailboxScope.Connection.ID
  public var from: String
  public var to, cc, bcc: [Recipient]
  public var copies: Bool?
  public var entries: Entries?
  public package(set) var conflict: Bool?
  public var subject: String
  public var body: [Block]
  public var attachments: [DraftAsset]?
  public var response: Response?
  public var quoted, signature: [Block]?
  public var signatureEdit: SignatureEdit?
  // Only an unanswered lookup may add a signature when reopening an unsigned Draft.
  package var signaturePending: Bool?
  public var updatedAt: Double

  public init(connection: MailboxScope.Connection.ID, from: String, updatedAt: Double) {
    id = .unique()
    self.connection = connection
    self.from = from
    self.updatedAt = updatedAt
    to = []
    cc = []
    bcc = []
    subject = ""
    body = [Block(kind: .paragraph, spans: [])]
  }

  public var assets: [DraftAsset] {
    (attachments ?? []) + (body + (quoted ?? [])).flatMap { $0.spans?.compactMap(\.image) ?? [] }
  }

  package func validate() throws {
    guard !from.isEmpty, updatedAt.isFinite,
      (to + cc + bcc).allSatisfy({ !$0.address.isEmpty && $0.name != "" }),
      entries?.to != "", entries?.cc != "", entries?.bcc != "", copies != false, conflict != false,
      response?.valid != false, attachments?.allSatisfy(\.valid) != false,
      !body.isEmpty, body.allSatisfy({ $0.valid(tables: true, images: true) }),
      quoted?.isEmpty != true,
      quoted?.allSatisfy({ $0.valid(tables: false, images: true) }) != false,
      signaturePending == nil
        || (signaturePending == true && signatureEdit == .unedited && signature == nil),
      signature?.isEmpty != true,
      signature?.allSatisfy({ $0.valid(tables: false, images: false) }) != false
    else { throw DraftFailure.invalid }
  }
}

public enum DraftFailure: Error, Equatable {
  case invalid, stale, unavailable, missingAsset, tooLarge, busy
}
