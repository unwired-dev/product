import Foundation
import MailDomain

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
    let suffix = zip(before.reversed(), after.reversed()).prefix { $0.utf8.elementsEqual($1.utf8) }.count
    let start = old.prefix(prefix).utf16.count
    let end = start + before.dropLast(suffix).utf16.count
    return try replacing(start..<end, with: Draft.paragraphs(String(after.dropLast(suffix))), typing: true).body
  }

  func replacing(_ range: Range<Int>, with blocks: Self, typing: Bool = false) throws -> (body: Self, caret: Int) {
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
    let (first, left, _) = try split(range.lowerBound)
    let (last, _, right) = try split(range.upperBound)
    var replacement = blocks
    var caret = range.lowerBound + blocks.text.utf16.count
    if typing || (blocks.count == 1 && blocks[0].kind == .paragraph && (!left.isEmpty || !right.isEmpty)) {
      var line = self[first]
      line.spans = left + (blocks[0].spans ?? [])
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
        caret += 1 // Only the separator before the template precedes its endpoint.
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
