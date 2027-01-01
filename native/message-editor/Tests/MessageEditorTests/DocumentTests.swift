import Foundation
import MessageDocument
import Testing

@Test func slashCommandEditsOnlyItsBlockAndPreservesStyledText() throws {
  let prefix = "👋\n  "
  var body = MessageBlock.paragraphs(prefix + "/hea")
  body[1].kind = .heading2
  var suffix = try #require(MessageBlock.paragraphs("Invoice").first?.spans?.first)
  suffix.marks = [.bold]
  let caret = body.text.utf16.count
  body[1].spans?.append(suffix)
  let query = try #require(SlashQuery(body, selection: caret..<caret))
  #expect(query.matches("Heading 2"))
  #expect(!query.matches("Subheading"))
  #expect(query.range.lowerBound == prefix.utf16.count)
  let original = body
  try query.apply(to: &body, kind: .heading2)
  #expect(body.text == prefix + "Invoice")
  #expect(body[0] == original[0])
  #expect(body[1].kind == .heading2)
  #expect(body[1].spans?.last == suffix)
  #expect(throws: DocumentFailure.invalid) { try query.apply(to: &body, kind: .quote) }
  #expect(body.text == prefix + "Invoice")
  body = original
  try query.apply(to: &body, kind: .quote)
  #expect(body[1].kind == .quote)
  #expect(body[1].spans?.last == suffix)
  body = original
  try query.apply(to: &body, kind: nil)
  #expect(body[1].kind == .heading2)
  #expect(body.text == prefix + "Invoice")
}

@Test func slashCommandStylesSubsequentTypingWithoutAddingALine() throws {
  var body = MessageBlock.paragraphs("/he")
  let query = try #require(SlashQuery(body, selection: 3..<3))
  try query.apply(to: &body, kind: .heading1)
  #expect(body.text.isEmpty)
  #expect(query.range.lowerBound == 0)
  body = try body.editing("Invoice")
  #expect(body.count == 1)
  #expect(body.first?.kind == .heading1)
  #expect(body.text == "Invoice")
}

@Test func slashCommandsIgnoreCodeAndNonemptySelections() throws {
  var body = MessageBlock.paragraphs("/  li")
  let query = try #require(SlashQuery(body, selection: 5..<5))
  #expect(query.matches("Numbered List"))
  #expect(!query.matches("Outline"))
  #expect(SlashQuery(MessageBlock.paragraphs("/👋"), selection: 2..<2) == nil)
  #expect(SlashQuery(body, selection: 1..<5) == nil)
  #expect(SlashQuery(MessageBlock.paragraphs("a/b"), selection: 3..<3) == nil)
  body[0].kind = .code
  #expect(SlashQuery(body, selection: 5..<5) == nil)
  body[0].kind = .paragraph
  body[0].spans?[0].marks = [.code]
  #expect(SlashQuery(body, selection: 5..<5) == nil)
}

@Test func formattingChangesOnlyTheSelectedTextAndBlocks() throws {
  var body = MessageBlock.paragraphs("One two\nThree")
  body = body.toggling(.bold, in: 4..<10)
  #expect(body[0].spans?.map(\.marks) == [nil, [.bold]])
  #expect(body[1].spans?.map(\.text) == ["Th", "ree"])
  #expect(body.marks(in: 4..<10) == [.bold] && body.marks(in: 3..<10).isEmpty)
  #expect(body.toggling(.bold, in: 4..<10) == MessageBlock.paragraphs("One two\nThree"))
  let list = body.toggling(.numbered, in: 0..<9)
  #expect(list.map(\.kind) == [.numbered, .numbered] && list.listNumbers == [1, 2])
  #expect(list.toggling(.numbered, in: 0..<9) == body)
  // A block that starts where the selection ends is not selected.
  let title = MessageBlock.paragraphs("A\nTitle")
  #expect(title.toggling(.bulleted, in: 0..<2).map(\.kind) == [.bulleted, .paragraph])
  #expect(title.toggling(.bulleted, in: 2..<2).map(\.kind) == [.paragraph, .bulleted])
  #expect(title.toggling(.bulleted, in: 0..<3).map(\.kind) == [.bulleted, .bulleted])
  // The style before the caret continues, and a new line keeps the list but not a heading.
  let typed = try list.typing(
    "One two!\n\nThree", replacing: nil, style: list.typingStyle(at: 7..<7))
  #expect(typed.map(\.kind) == [.numbered, .numbered, .numbered])
  #expect(typed[0].spans?.last?.text == "two!" && typed[0].spans?.last?.marks == [.bold])
  let heading = MessageBlock.paragraphs("Title").toggling(.heading1, in: 0..<0)
  let after = try heading.typing(
    "Title\n", replacing: NSRange(location: 5, length: 0), style: MessageSpan(""))
  #expect(after.map(\.kind) == [.heading1, .paragraph])
  let before = try heading.typing(
    "\nTitle", replacing: NSRange(location: 0, length: 0), style: MessageSpan(""))
  #expect(before.map(\.kind) == [.paragraph, .heading1])
}

@Test func linksOpenAtTheCaretAndRejectUnsafeDestinations() throws {
  let body = MessageBlock.paragraphs("See the plan")
  #expect(body.link(at: 5..<5) == nil)
  let chosen = try #require(body.link(at: 8..<12))
  #expect(chosen.text == "plan" && chosen.destination.isEmpty)
  let linked = try body.linking(chosen, text: "new plan", to: "https://example.org/plan")
  #expect(linked.text == "See the new plan")
  let link = try #require(linked.link(at: 10..<10))
  #expect(link.range == 8..<16 && link.destination == "https://example.org/plan")
  // Text typed after a link is not part of it.
  #expect(linked.typingStyle(at: 16..<16).link == nil)
  #expect(linked.typingStyle(at: 10..<10).link == link.destination)
  #expect(try linked.linking(link, text: link.text, to: nil).text == linked.text)
  // Two spellings of one character have different lengths, and the link keeps the new one.
  let accent = MessageBlock.paragraphs("\u{e9}x")
  let spelled = try accent.linking(
    try #require(accent.link(at: 0..<1)), text: "e\u{301}", to: "https://example.org/")
  #expect(spelled.text.utf16.count == 3)
  #expect(try linked.linking(link, text: link.text, to: nil).link(at: 10..<10) == nil)
  for refused in ["", " ", "a\nb", "a\u{2028}b", "a\u{fffc}b", "\u{fffc}\u{301}"] {
    #expect(!MessageLink.accepts(text: refused))
    #expect(throws: DocumentFailure.self) {
      try body.linking(chosen, text: refused, to: "https://example.org/plan")
    }
  }
  for mode in [ReplacementMode.typing, .assistance] {
    #expect(throws: DocumentFailure.invalid) { try body.replacing(0..<1, with: [], mode: mode) }
  }
  #expect(MessageLink.destination(" mailto:ana@example.org ") == "mailto:ana@example.org")
  for unsafe in ["javascript:alert(1)", "example.org", "https://", "https:///x", "https://a b"] {
    #expect(MessageLink.destination(unsafe) == nil)
  }
}
