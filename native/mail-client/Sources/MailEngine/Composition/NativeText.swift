import Foundation
import MailDomain

enum ReplacementMode { case template, typing, assistance }

extension Array where Element == Draft.Block {
  public var text: String {
    map { $0.spans?.map(\.text).joined() ?? "\u{fffc}" }.joined(separator: "\n")
  }

  package var supportsNativeEditing: Bool {
    !contains { $0.kind == .table || $0.spans?.contains { $0.image != nil } == true }
  }

  /// A native text change replaces only the changed range. Keep semantic runs on either side.
  package func editing(_ input: String) throws -> Self {
    let old = text
    if old.utf8.elementsEqual(input.utf8) { return self }
    guard supportsNativeEditing, !input.contains("\u{fffc}") else { throw DraftFailure.invalid }
    let prefix = zip(old, input).prefix { $0.utf8.elementsEqual($1.utf8) }.count
    let before = old.dropFirst(prefix)
    let after = input.dropFirst(prefix)
    let suffix = zip(before.reversed(), after.reversed()).prefix { $0.utf8.elementsEqual($1.utf8) }
      .count
    let start = old.prefix(prefix).utf16.count
    let end = start + before.dropLast(suffix).utf16.count
    return try replacing(
      start..<end, with: Draft.paragraphs(String(after.dropLast(suffix))), mode: .typing
    ).body
  }

  func replacing(_ range: Range<Int>, with blocks: Self, mode: ReplacementMode = .template) throws
    -> (body: Self, caret: Int)
  {
    func split(_ offset: Int) throws -> (Int, [Draft.Span], [Draft.Span]) {
      var remaining = offset
      for (index, block) in enumerated() {
        guard let spans = block.spans else { throw DraftFailure.invalid }
        var left = [Draft.Span]()
        for (i, span) in spans.enumerated() {
          let count = span.text.utf16.count
          if remaining < count {
            guard let cut = Range(NSRange(location: 0, length: remaining), in: span.text) else {
              throw DraftFailure.invalid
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
      throw DraftFailure.invalid
    }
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
        var merged = [Draft.Span]()
        for span in replacement[index].spans ?? [] {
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
        replacement[index].spans = merged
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
}
