import Foundation

/// How inserted blocks join the text around them.
public enum ReplacementMode {
  /// They keep their own kinds and styles.
  case template
  /// They continue the block and take the styles they bring.
  case typing
  /// They take the kinds and styles of the text they replace.
  case assistance
}

/// Positions are UTF-16 offsets in the native editor, including the newline between blocks.
public struct SlashQuery: Equatable {
  public let range: Range<Int>
  public let text: String
  private let block: Int

  public init?(_ body: [MessageBlock], selection: Range<Int>) {
    guard selection.isEmpty, selection.lowerBound >= 0, body.supportsNativeEditing else {
      return nil
    }
    let caret = selection.lowerBound
    var start = 0
    for (index, line) in body.enumerated() {
      guard let spans = line.spans else { return nil }
      let value = spans.map(\.text).joined()
      let end = start + value.utf16.count
      if caret > end {
        start = end + 1
        continue
      }
      let position = String.Index(utf16Offset: caret - start, in: value)
      guard line.kind != .code, position == value.endIndex || value.indices.contains(position)
      else { return nil }
      let typed = value[..<position].drop(while: \.isWhitespace)
      guard typed.first == "/" else { return nil }
      range = (caret - typed.utf16.count)..<caret
      var offset = start
      for span in spans {
        offset += span.text.utf16.count
        if offset > range.lowerBound {
          guard span.marks?.contains(.code) != true else { return nil }
          break
        }
      }
      text = String(typed.dropFirst())
      block = index
      return
    }
    return nil
  }

  public func matches(_ title: String) -> Bool {
    let wanted = text.drop(while: \.isWhitespace).lowercased()
    let label = title.lowercased()
    return label.hasPrefix(wanted) || label.contains(" " + wanted)
  }

  public func apply(to body: inout [MessageBlock], kind: MessageBlock.Kind?) throws {
    let end = range.upperBound
    guard kind != .table, SlashQuery(body, selection: end..<end) == self else {
      throw DocumentFailure.invalid
    }
    body = try body.replacing(range, with: MessageBlock.paragraphs(""), mode: .typing).body
    if let kind { body[block].kind = kind }
  }
}

extension Array where Element == MessageBlock {
  public var text: String {
    map { $0.spans?.map(\.text).joined() ?? "\u{fffc}" }.joined(separator: "\n")
  }

  public var supportsNativeEditing: Bool {
    !contains { $0.kind == .table || $0.spans?.contains { $0.image != nil } == true }
  }

  /// A native text change replaces only the changed range. Keep semantic runs on either side.
  public func editing(_ input: String, replacing range: NSRange? = nil) throws -> Self {
    guard let change = try change(to: input, replacing: range) else { return self }
    return try replacing(
      change.range, with: MessageBlock.paragraphs(change.inserted), mode: .typing
    ).body
  }

  public func change(to input: String, replacing range: NSRange?) throws -> (
    range: Range<Int>, inserted: String
  )? {
    let old = text
    if old.utf8.elementsEqual(input.utf8) { return nil }
    guard supportsNativeEditing, !input.unicodeScalars.contains("\u{fffc}") else {
      throw DocumentFailure.invalid
    }
    // Repeated characters make a text diff ambiguous. Trust the native edit only
    // when it accounts for the complete change, including any autocorrection.
    if let range, let removed = Range(range, in: old) {
      let length = input.utf16.count - (old.utf16.count - range.length)
      if length >= 0,
        let inserted = Range(NSRange(location: range.location, length: length), in: input),
        old[..<removed.lowerBound].utf8.elementsEqual(input[..<inserted.lowerBound].utf8),
        old[removed.upperBound...].utf8.elementsEqual(input[inserted.upperBound...].utf8)
      {
        return (range.location..<NSMaxRange(range), String(input[inserted]))
      }
    }
    let prefix = zip(old, input).prefix { $0.utf8.elementsEqual($1.utf8) }.count
    let before = old.dropFirst(prefix)
    let after = input.dropFirst(prefix)
    let suffix = zip(before.reversed(), after.reversed()).prefix { $0.utf8.elementsEqual($1.utf8) }
      .count
    let start = old.prefix(prefix).utf16.count
    let end = start + before.dropLast(suffix).utf16.count
    return (start..<end, String(after.dropLast(suffix)))
  }

  public func replacing(_ range: Range<Int>, with blocks: Self, mode: ReplacementMode = .template)
    throws
    -> (body: Self, caret: Int)
  {
    func split(_ offset: Int) throws -> (Int, [MessageSpan], [MessageSpan]) {
      var remaining = offset
      for (index, block) in enumerated() {
        guard let spans = block.spans else { throw DocumentFailure.invalid }
        var left = [MessageSpan]()
        for (i, span) in spans.enumerated() {
          let count = span.text.utf16.count
          if remaining < count {
            guard let cut = Range(NSRange(location: 0, length: remaining), in: span.text) else {
              throw DocumentFailure.invalid
            }
            var piece = span
            piece.text = String(span.text[cut])
            if !piece.text.isEmpty { left.append(piece) }
            piece.text = String(span.text[cut.upperBound...])
            return (index, left, [piece] + spans.dropFirst(i + 1))
          }
          left.append(span)
          remaining -= count
        }
        if remaining == 0 { return (index, left, []) }
        remaining -= 1
      }
      throw DocumentFailure.invalid
    }
    guard mode == .template || !blocks.isEmpty else { throw DocumentFailure.invalid }
    let (first, left, start) = try split(range.lowerBound)
    let (last, end, right) = try split(range.upperBound)
    var replacement = blocks
    var caret = range.lowerBound + blocks.text.utf16.count
    if mode == .assistance {
      // Match semantic-document.ts splice: paint comes from the adjacent text. Replacements
      // keep the first selected link, insertions join only a link spanning the caret.
      let style = left.last ?? right.first
      let inside = left.last?.link == right.first?.link ? right.first?.link : nil
      let link = range.isEmpty ? inside : start.first?.link
      // A trailing newline leaves the next block entirely outside the selection.
      let atStart = last > first && end.isEmpty
      let lastSelected = atStart ? last - 1 : last
      for index in replacement.indices {
        let spans = (replacement[index].spans ?? []).map { span in
          var run = span
          if let style, style.image == nil {
            run = style
            run.text = span.text
          }
          run.link = link
          return run
        }
        if index == replacement.count - 1, atStart || !right.isEmpty,
          index > 0 || (atStart && left.isEmpty)
        {
          replacement[index] = self[last]
        } else if first + index <= lastSelected {
          replacement[index] = self[first + index]
        } else {
          replacement[index] = self[first]
          let kind = self[lastSelected].kind
          replacement[index].kind =
            [.bulleted, .numbered, .quote, .code].contains(kind) ? kind : .paragraph
        }
        replacement[index].spans = spans
      }
    }
    if mode != .template
      || (blocks.count == 1 && blocks[0].kind == .paragraph && (!left.isEmpty || !right.isEmpty))
    {
      var line = mode == .assistance ? replacement[0] : self[first]
      line.spans = left + (replacement[0].spans ?? [])
      replacement[0] = line
      replacement[replacement.count - 1].spans?.append(contentsOf: right)
      for index in Set([0, replacement.count - 1]) {
        replacement[index].spans = merged(replacement[index].spans ?? [])
      }
    } else {
      if !left.isEmpty {
        var line = self[first]
        line.spans = left
        replacement.insert(line, at: 0)
        caret += 1  // Only the separator before the template precedes its endpoint.
      }
      if !right.isEmpty {
        var line = self[last]
        line.spans = right
        replacement.append(line)
      }
    }
    var result = self
    result.replaceSubrange(first...last, with: replacement)
    return (result, caret)
  }

  /// Joins neighboring runs of one style.
  func merged(_ spans: [MessageSpan]) -> [MessageSpan] {
    var merged = [MessageSpan]()
    for span in spans {
      var style = span
      if let previous = merged.last {
        style.text = previous.text
        if style == previous {
          merged[merged.count - 1].text += span.text
          continue
        }
      }
      merged.append(span)
    }
    return merged
  }
}
