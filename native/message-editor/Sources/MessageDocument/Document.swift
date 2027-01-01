import Foundation

// Drafts, signatures and templates store these types: the v1 wire model in mail-core's
// draft-model.ts and semantic-document.ts.
// Incomplete imports are durable placeholders. A complete descriptor is never proof of local bytes.
public struct MessageAsset: Codable, Equatable, Sendable {
  /// The largest file that a message takes, in bytes.
  public static let limit = 25 * 1024 * 1024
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

  public var valid: Bool {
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

public struct MessageSpan: Codable, Equatable, Sendable {
  public enum Mark: String, Codable, Sendable {
    case bold, italic, underline, strikethrough, code
  }
  public var text: String
  public var marks: [Mark]?
  public var link, color, background, font: String?
  public var size: Double?
  public var image: MessageAsset?
  public var width: Int?

  public init(_ text: String) { self.text = text }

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

public struct MessageBlock: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable {
    case paragraph, heading1, heading2, heading3, bulleted, numbered, quote, code, table
  }
  public enum Alignment: String, Codable, Sendable { case center, right, justify }
  public struct Cell: Codable, Equatable, Sendable {
    public var blocks: [MessageBlock]
    public var header: Bool?
    public var columns, rows: Int?
  }
  public var kind: Kind
  public var spans: [MessageSpan]?
  public var align: Alignment?
  public var indent: Int?
  public var rows: [[Cell]]?

  public init(kind: Kind, spans: [MessageSpan]? = nil) {
    self.kind = kind
    self.spans = spans
  }

  /// One paragraph for each line of the text.
  public static func paragraphs(_ text: String) -> [MessageBlock] {
    text.split(omittingEmptySubsequences: false) { ["\n", "\r", "\r\n"].contains($0) }.map {
      MessageBlock(kind: .paragraph, spans: $0.isEmpty ? [] : [MessageSpan(String($0))])
    }
  }

  public func valid(tables: Bool, images: Bool) -> Bool {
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

public enum DocumentFailure: Error, Equatable {
  /// The document cannot hold the change.
  case invalid
}

extension String {
  /// Whether anything in the text shows. Spaces and invisible characters do not.
  public var hasVisibleText: Bool {
    unicodeScalars.contains {
      !$0.properties.isWhitespace && $0.properties.generalCategory != .format
        && $0.properties.generalCategory != .nonspacingMark
        && $0.properties.generalCategory != .control
    }
  }
}
