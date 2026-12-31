import MailDomain
import MailEngine
import MessageDocument
import SwiftUI

/// Edit only the changed range. Existing block kinds, marks and links survive a round trip.
@Observable public final class SettingsDocument {
  public private(set) var blocks: [Draft.Block]
  public var selection = AttributedTextSelection() {
    didSet {
      if let typing, range != typing.caret..<typing.caret { self.typing = nil }
    }
  }
  private var display: AttributedString
  private var typing: (caret: Int, style: Draft.Span)?
  private var target: MessageLink?
  public var linkText = ""
  public var destination = ""
  public var linked: Bool { target?.destination.isEmpty == false }
  public var validLink: Bool {
    MessageLink.accepts(text: linkText) && MessageLink.destination(destination) != nil
  }

  private let bodyFont: Font

  public init(_ blocks: [Draft.Block], font: Font = .body) {
    bodyFont = font
    self.blocks = blocks
    display = Self.render(blocks, font: font)
    selection = .init(insertionPoint: display.endIndex)
  }

  public var text: AttributedString {
    get { display }
    set {
      let input = String(newValue.characters)
      let selected = range
      guard let change = try? blocks.change(to: input, replacing: NSRange(selected)) else { return }
      if change.range != selected { typing = nil }
      guard
        let edited = try? blocks.typing(
          input, replacing: NSRange(change.range),
          style: typing?.style ?? blocks.typingStyle(at: change.range))
      else { return }
      typing?.caret = change.range.lowerBound + change.inserted.utf16.count
      blocks = edited
      display = Self.render(edited, font: bodyFont)
    }
  }

  private static func render(_ blocks: [Draft.Block], font bodyFont: Font) -> AttributedString {
    var result = AttributedString()
    for (index, block) in blocks.enumerated() {
      if index > 0 { result += AttributedString("\n") }
      for span in block.spans ?? [] {
        var run = AttributedString(span.text)
        let marks = span.marks ?? []
        var font = bodyFont
        if marks.contains(.bold) { font = font.bold() }
        if marks.contains(.italic) { font = font.italic() }
        run.font = font
        if marks.contains(.underline) || span.link != nil { run.underlineStyle = .single }
        if marks.contains(.strikethrough) { run.strikethroughStyle = .single }
        result += run
      }
    }
    return result
  }

  private var range: Range<Int> {
    func offset(_ index: AttributedString.Index) -> Int {
      String(display[..<index].characters).utf16.count
    }
    switch selection.indices(in: display) {
    case .insertionPoint(let index):
      let start = offset(index)
      return start..<start
    case .ranges(let ranges):
      guard let first = ranges.ranges.first else { return 0..<0 }
      return offset(first.lowerBound)..<offset(first.upperBound)
    }
  }

  public func toggle(_ mark: Draft.Span.Mark) {
    let range = range
    if range.isEmpty {
      var style = typing?.style ?? blocks.typingStyle(at: range)
      style.set(mark, on: style.marks?.contains(mark) != true)
      typing = (range.lowerBound, style)
    } else {
      blocks = blocks.toggling(mark, in: range)
      display.transform(updating: &selection) { $0 = Self.render(blocks, font: bodyFont) }
    }
  }

  public func insert(_ variable: String) {
    var value = display
    var next = selection
    value.replaceSelection(&next, with: AttributedString("{\(variable)}"))
    text = value
    selection = next
  }

  public func beginLink() {
    target = blocks.link(at: range) ?? MessageLink(range: range, text: "", destination: "")
    linkText = target?.text ?? ""
    destination = target?.destination ?? ""
  }

  public func applyLink(removing: Bool = false) {
    guard let target, removing || validLink,
      let edited = try? blocks.linking(
        target, text: removing ? target.text : linkText,
        to: removing ? nil : MessageLink.destination(destination))
    else { return }
    typing = nil
    blocks = edited
    display = Self.render(edited, font: bodyFont)
    selection = .init(insertionPoint: display.endIndex)
  }
}
