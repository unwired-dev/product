import Foundation

// The v1 wire model in mail-core's draft-model.ts and semantic-document.ts.
// Incomplete imports are durable placeholders. A complete descriptor is never proof of local bytes.
public struct DraftAsset: Codable, Equatable, Sendable {
  /// The largest file that a Draft takes, in bytes.
  package static let limit = 25 * 1024 * 1024
  public enum State: String, Codable, Sendable { case importing, cancelled, failed, complete }
  public let id: String
  public var name, type: String
  public var state: State
  public var size: Int?
  public var digest, reason: String?
  public var notDownloaded: Bool?

  public init(name: String, type: String) {
    id = UUID().uuidString.lowercased().replacing("-", with: "")
    self.name = name
    self.type = type
    state = .importing
  }

  package var valid: Bool {
    guard !name.isEmpty, id.wholeMatch(of: #/[0-9a-z]{8,64}/#) != nil else { return false }
    if state == .complete {
      return reason == nil && notDownloaded == nil
        && size.map { (0...Self.limit).contains($0) } == true
        && digest?.wholeMatch(of: #/[0-9a-f]{64}/#) != nil
    }
    guard size == nil, digest == nil else { return false }
    if state == .failed {
      return (reason == nil || reason == "too-large") && notDownloaded != false
    }
    return reason == nil && notDownloaded == nil
  }
}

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

  public struct Span: Codable, Equatable, Sendable {
    public enum Mark: String, Codable, Sendable {
      case bold, italic, underline, strikethrough, code
    }
    public var text: String
    public var marks: [Mark]?
    public var link, color, background, font: String?
    public var size: Double?
    public var image: DraftAsset?
    public var width: Int?

    func valid(images: Bool) -> Bool {
      guard !text.isEmpty, marks?.isEmpty != true else { return false }
      if let image {
        return images && text == "\u{fffc}" && image.valid && [nil, 320, 640, 1024].contains(width)
          && link == nil && color == nil && background == nil && font == nil && size == nil
      }
      if let link, link.wholeMatch(of: #/(?i:https?://|mailto:|tel:)[^\s\p{Cc}]+/#) == nil {
        return false
      }
      for value in [color, background].compactMap(\.self)
      where value.wholeMatch(of: #/#[0-9a-f]{6}/#) == nil {
        return false
      }
      if let font {
        let family = #"(?:[\p{L}\p{N}_-]+(?: [\p{L}\p{N}_-]+)*|"[^"\\\p{Cc}]+")"#
        guard
          font.range(of: "^" + family + "(?:, " + family + ")*\\z", options: .regularExpression)
            != nil
        else { return false }
      }
      return width == nil && (size ?? 1) > 0 && !text.utf8.contains(10)
        && !text.unicodeScalars.contains("\u{fffc}")
    }
  }

  public struct Block: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
      case paragraph, heading1, heading2, heading3, bulleted, numbered, quote, code, table
    }
    public enum Alignment: String, Codable, Sendable { case center, right, justify }
    public struct Cell: Codable, Equatable, Sendable {
      public var blocks: [Block]
      public var header: Bool?
      public var columns, rows: Int?
    }
    public var kind: Kind
    public var spans: [Span]?
    public var align: Alignment?
    public var indent: Int?
    public var rows: [[Cell]]?

    package func valid(tables: Bool, images: Bool) -> Bool {
      if kind != .table {
        return rows == nil && [nil, 1, 2].contains(indent)
          && spans?.allSatisfy { $0.valid(images: images) } == true
      }
      guard tables, spans == nil, align == nil, indent == nil, let rows, !rows.isEmpty else {
        return false
      }
      return rows.allSatisfy { row in
        !row.isEmpty
          && row.allSatisfy { cell in
            cell.header != false && (2...1000).contains(cell.columns ?? 2)
              && (2...1000).contains(cell.rows ?? 2)
              && !cell.blocks.isEmpty
              && cell.blocks.allSatisfy { $0.valid(tables: false, images: false) }
          }
      }
    }
  }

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
  /// Storage did not say whether it made the change, and could not be read since.
  case unacknowledged
}
