import Foundation

/// The link the Link Editor opens, or selected text still to link, which has no destination yet.
public struct MessageLink: Equatable {
  public let range: Range<Int>
  public let text, destination: String

  public init(range: Range<Int>, text: String, destination: String) {
    self.range = range
    self.text = text
    self.destination = destination
  }

  /// Whether a link can show this text: one line with no inline-image placeholder.
  public static func accepts(text: String) -> Bool {
    !text.allSatisfy(\.isWhitespace) && !text.contains(where: \.isNewline)
      && !text.unicodeScalars.contains("\u{fffc}")
  }

  /// A web, mail or telephone address. Web addresses need a host that every URL parser agrees on.
  public static func destination(_ input: String) -> String? {
    let href = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard href.wholeMatch(of: #/(?i:https?://|mailto:|tel:)[^\s\p{Cc}]+/#) != nil else {
      return nil
    }
    guard href.lowercased().hasPrefix("http") else { return href }
    guard href.wholeMatch(of: #/(?i:https?://)[^/\\?#]+(?:[/?#].*)?/#) != nil,
      URLComponents(string: href)?.host?.isEmpty == false
    else { return nil }
    return href
  }
}

extension MessageBlock.Kind {
  public var isList: Bool { self == .bulleted || self == .numbered }
  /// Return continues these. A paragraph follows a heading.
  package var continues: Bool { isList || self == .quote || self == .code }
  var continued: Self { continues ? self : .paragraph }
}

/// Positions are UTF-16 offsets in the native editor, including the newline between blocks.
extension Array where Element == MessageBlock {
  package var lines: [Range<Int>] {
    var start = 0
    return map { block in
      let length = block.spans?.reduce(0) { $0 + $1.text.utf16.count } ?? 1
      defer { start += length + 1 }
      return start..<(start + length)
    }
  }

  package func blocks(in selection: Range<Int>) -> Range<Int> {
    let lines = lines
    let first = lines.firstIndex { $0.upperBound >= selection.lowerBound } ?? lines.endIndex
    let end = lines.lastIndex { $0.lowerBound <= selection.upperBound }.map { $0 + 1 } ?? first
    return first..<Swift.max(first, end)
  }

  /// The blocks a format command changes. One that starts where selected text ends is not selected.
  private func formatted(in selection: Range<Int>) -> Range<Int> {
    blocks(
      in: selection.isEmpty
        ? selection : selection.lowerBound..<(selection.upperBound - 1))
  }

  /// The style typed text takes: the selected text's, else that of the character before the caret,
  /// or after it at the start of a block. Only a caret inside a link extends the link.
  public func typingStyle(at selection: Range<Int>) -> MessageSpan {
    func style(at offset: Int) -> MessageSpan? {
      for (block, line) in zip(self, lines) where line.contains(offset) {
        var end = line.lowerBound
        for span in block.spans ?? [] {
          end += span.text.utf16.count
          if offset < end { return span.image == nil ? span : nil }
        }
      }
      return nil
    }
    let next = style(at: selection.lowerBound)
    var result = next
    if selection.isEmpty {
      let previous = style(at: selection.lowerBound - 1)
      result = previous ?? next
      if previous?.link != next?.link { result?.link = nil }
    }
    result?.text = ""
    return result ?? MessageSpan("")
  }

  /// The marks every selected character has.
  package func marks(in selection: Range<Int>) -> Set<MessageSpan.Mark> {
    if selection.isEmpty { return Set(typingStyle(at: selection).marks ?? []) }
    var shared: Set<MessageSpan.Mark>?
    _ = restyling(selection) {
      shared = (shared ?? Set($0.marks ?? [])).intersection($0.marks ?? [])
    }
    return shared ?? []
  }

  /// Adds a mark to the selected text, or removes it when every selected character has it.
  public func toggling(_ mark: MessageSpan.Mark, in selection: Range<Int>) -> Self {
    let on = !marks(in: selection).contains(mark)
    return restyling(selection) { $0.set(mark, on: on) }
  }

  /// Gives the selected blocks a kind, or makes them paragraphs when they all have it.
  package func toggling(_ kind: MessageBlock.Kind, in selection: Range<Int>) -> Self {
    let on = !self[formatted(in: selection)].allSatisfy { $0.kind == kind }
    return setting(on ? kind : .paragraph, in: selection)
  }

  package func setting(_ kind: MessageBlock.Kind, in selection: Range<Int>) -> Self {
    var body = self
    for index in formatted(in: selection) where body[index].kind != .table {
      body[index].kind = kind
      if !kind.isList { body[index].indent = nil }
    }
    return body
  }

  /// The list items a format command changes.
  package func listItems(in selection: Range<Int>) -> [Int] {
    formatted(in: selection).filter { self[$0].kind.isList }
  }

  /// Moves the selected list items in or out by levels and leaves other blocks alone. Nil without
  /// a list item, or when one would leave the three levels.
  package func indenting(by step: Int, in selection: Range<Int>) -> Self? {
    let items = listItems(in: selection)
    guard !items.isEmpty else { return nil }
    var body = self
    for index in items {
      let level = (self[index].indent ?? 0) + step
      guard 0...2 ~= level else { return nil }
      body[index].indent = level == 0 ? nil : level
    }
    return body
  }

  /// Typed or pasted text takes `style`, and the blocks it creates continue the one it splits.
  /// The kinds match `splice` in semantic-document.ts.
  public func typing(_ input: String, replacing range: NSRange?, style: MessageSpan) throws -> Self
  {
    guard let change = try change(to: input, replacing: range) else { return self }
    var blocks = MessageBlock.paragraphs(change.inserted)
    for index in blocks.indices {
      blocks[index].spans = blocks[index].spans?.map { span in
        var run = style
        run.text = span.text
        return run
      }
    }
    var body = try replacing(change.range, with: blocks, mode: .typing).body
    let touched = self.blocks(in: change.range)
    guard let first = touched.first, let end = touched.last else { return body }
    let source = self[first]
    let last = first + blocks.count - 1
    let atStart = lines[first].lowerBound == change.range.lowerBound
    // Return at the start of a block inserts one before it.
    let above = atStart && blocks.count > 1 && blocks[0].spans?.isEmpty == true
    for index in first...last {
      let kind = index == (above ? last : first) ? source.kind : source.kind.continued
      body[index].kind = kind
      body[index].align = source.align
      body[index].indent = kind.isList ? source.indent : nil
    }
    // A change that ends at the start of a later block leaves that block as it was.
    if end > first, lines[end].lowerBound == change.range.upperBound, atStart || blocks.count > 1 {
      body[last].kind = self[end].kind
      body[last].align = self[end].align
      body[last].indent = self[end].indent
    }
    return body
  }

  /// The link around the selection or beside the caret, else selected text of one block to link.
  public func link(at selection: Range<Int>) -> MessageLink? {
    guard supportsNativeEditing, let index = blocks(in: selection).first,
      selection.upperBound <= lines[index].upperBound
    else { return nil }
    var runs = [MessageLink]()
    var start = lines[index].lowerBound
    for span in self[index].spans ?? [] {
      let end = start + span.text.utf16.count
      if let href = span.link {
        if let last = runs.last, last.destination == href, last.range.upperBound == start {
          runs[runs.count - 1] = MessageLink(
            range: last.range.lowerBound..<end, text: last.text + span.text, destination: href)
        } else {
          runs.append(MessageLink(range: start..<end, text: span.text, destination: href))
        }
      }
      start = end
    }
    let holding = runs.filter {
      $0.range.lowerBound <= selection.lowerBound && selection.upperBound <= $0.range.upperBound
    }
    if let link = holding.first { return link }
    guard !selection.isEmpty, !runs.contains(where: { $0.range.overlaps(selection) }),
      let range = Range(NSRange(selection), in: text)
    else { return nil }
    return MessageLink(range: selection, text: String(text[range]), destination: "")
  }

  /// Links new or existing text, or removes the link when `destination` is nil. New text takes the
  /// style of the link's start.
  public func linking(_ link: MessageLink, text: String, to destination: String?) throws -> Self {
    let body = restyling(link.range) { $0.link = destination }
    if text.utf8.elementsEqual(link.text.utf8) { return body }
    guard MessageLink.accepts(text: text) else { throw DocumentFailure.invalid }
    var run = body.typingStyle(at: link.range)
    run.link = destination
    run.text = text
    var blocks = MessageBlock.paragraphs(text)
    blocks[0].spans = [run]
    return try body.replacing(link.range, with: blocks, mode: .typing).body
  }

  /// Each numbered item's number, and zero for other blocks. Nested items do not restart a count.
  package var listNumbers: [Int] {
    var levels = [(kind: MessageBlock.Kind, count: Int)]()
    return map { block in
      guard block.kind.isList else {
        levels.removeAll()
        return 0
      }
      let level = block.indent ?? 0
      levels.removeLast(Swift.max(0, levels.count - level - 1))
      while levels.count <= level { levels.append((.paragraph, 0)) }
      levels[level] = (block.kind, levels[level].kind == block.kind ? levels[level].count + 1 : 1)
      return block.kind == .numbered ? levels[level].count : 0
    }
  }

  private func restyling(_ range: Range<Int>, _ change: (inout MessageSpan) -> Void) -> Self {
    var body = self
    for (index, line) in zip(indices, lines) where range.overlaps(line) {
      guard let spans = self[index].spans else { continue }
      var start = line.lowerBound
      var result = [MessageSpan]()
      for span in spans {
        let units = [UInt16](span.text.utf16)
        let end = start + units.count
        let cuts = [start, range.lowerBound, range.upperBound, end].map {
          Swift.min(Swift.max($0, start), end)
        }
        for (from, to) in zip(cuts, cuts.dropFirst()) where from < to {
          var piece = span
          piece.text = String(decoding: units[(from - start)..<(to - start)], as: UTF16.self)
          if range.contains(from) { change(&piece) }
          result.append(piece)
        }
        start = end
      }
      body[index].spans = merged(result)
    }
    return body
  }
}

extension MessageSpan {
  private static let order: [Mark] = [.bold, .italic, .underline, .strikethrough, .code]

  public mutating func set(_ mark: Mark, on: Bool) {
    let next = Self.order.filter { $0 == mark ? on : marks?.contains($0) == true }
    marks = next.isEmpty ? nil : next
  }
}
