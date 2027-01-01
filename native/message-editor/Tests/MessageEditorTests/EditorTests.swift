import MessageDocument
import SwiftUI
import Testing

@testable import MessageEditor

/// Holds a document in memory, as a composer holds a Draft.
@MainActor private final class TestHost: DocumentEditorHost {
  var document: [MessageBlock]
  private(set) var refused = false
  let allowsUndo = true
  let paragraphGap: CGFloat = 12
  #if os(macOS)
    private(set) lazy var editor = DocumentEditor(self)
  #else
    private(set) lazy var editor = DocumentEditor(self, ink: .label)
  #endif

  init(_ document: [MessageBlock] = MessageBlock.paragraphs("")) {
    self.document = document
    editor.mount()
  }

  func edit(_ change: @MainActor (inout [MessageBlock]) throws -> Void) {
    var next = document
    do {
      try change(&next)
      document = next
    } catch { refused = true }
  }
  func textChanged() {}
  func unmounted() {}
  #if os(macOS)
    func escape() -> Bool { false }
  #else
    func slashMenu(for query: SlashQuery) -> (title: String, commands: [SlashMenu.Command])? { nil }
    func run(_ command: String) {}
  #endif
}

#if os(macOS)
  @Test @MainActor func formatBarFollowsTheEditorAndItsUndo() throws {
    let host = TestHost()
    let (editor, view) = (host.editor, host.editor.view)
    let window = NSWindow()
    window.contentView = view
    func type(_ text: String) { view.insertText(text, replacementRange: view.selectedRange()) }
    type("Plans ")
    editor.toggle(.bold)
    #expect(host.editor.format.marks == [.bold])
    type("now")
    #expect(host.document[0].spans?.map(\.text) == ["Plans ", "now"])
    #expect(host.document[0].spans?.last?.marks == [.bold] && host.editor.format.marks == [.bold])
    type("\n")
    editor.choose(.bulleted)
    type("First")
    type("\n")
    #expect(host.document.map(\.kind) == [.paragraph, .bulleted, .bulleted])
    #expect(host.editor.format.kind == .bulleted && view.markers.count == 2)
    // Return in an empty item ends the list without adding a line.
    type("\n")
    #expect(host.document.map(\.kind) == [.paragraph, .bulleted, .paragraph])
    #expect(host.editor.format.kind == .paragraph && view.string == "Plans now\nFirst\n")
    // Choosing a list again turns it off, and Command-B works while the body has focus.
    view.setSelectedRange(NSRange(location: 2, length: 0))
    editor.toggle(.numbered)
    #expect(host.document[0].kind == .numbered && host.editor.format.kind == .numbered)
    editor.toggle(.numbered)
    #expect(host.document[0].kind == .paragraph && host.editor.format.kind == .paragraph)
    window.makeFirstResponder(view)
    let bold = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "b",
        charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11))
    #expect(window.performKeyEquivalent(with: bold) && host.editor.format.marks == [.bold])
    #expect(window.performKeyEquivalent(with: bold) && host.editor.format.marks.isEmpty)
    view.setSelectedRange(NSRange(location: 0, length: 5))
    let plain = host.document
    // The test runs in one event, whose changes AppKit would undo together.
    let undo = try #require(view.undoManager)
    undo.removeAllActions()
    editor.toggle(.italic)
    #expect(host.editor.format.marks == [.italic] && host.document != plain)
    undo.undo()
    #expect(host.document == plain && view.string == plain.text)
    undo.removeAllActions()
    let link = try #require(host.editor.format.link)
    editor.link(link, of: plain, text: "Plan", to: "https://example.org/")
    #expect(view.string == "Plan now\nFirst\n")
    #expect(host.document[0].spans?.first?.link == "https://example.org/")
  }

  @Test @MainActor func formatMenuIndentsTheSelectedListItemsWithinThreeLevels() throws {
    final class KeyWindow: NSWindow {
      var key = true
      override var isKeyWindow: Bool { key }
    }
    var body = MessageBlock.paragraphs("Intro\nOne\nTwo\nEnd")
    for index in 1...2 { body[index].kind = .bulleted }
    let host = TestHost(body)
    let view = host.editor.view
    let window = KeyWindow()
    window.contentView = view
    window.makeFirstResponder(view)
    let menu = NSMenu()
    for action in [
      #selector(ListIndentCommands.increaseIndent), #selector(ListIndentCommands.decreaseIndent),
    ] {
      menu.addItem(withTitle: "", action: action, keyEquivalent: "").target = view
    }
    func enabled() -> [Bool] {
      menu.update()
      return menu.items.map(\.isEnabled)
    }
    func levels() -> [Int?] { host.document.map(\.indent) }
    func select(_ range: Range<Int>) { view.setSelectedRange(NSRange(range)) }
    // Neither works outside a list.
    select(2..<2)
    #expect(enabled() == [false, false])
    // A selection moves only its list items, and stops where the last one's line starts.
    select(2..<10)
    #expect(enabled() == [true, false])
    menu.performActionForItem(at: 0)
    #expect(levels() == [nil, 1, nil, nil] && enabled() == [true, true])
    // An item at the last or first level holds back the others.
    select(7..<11)
    #expect(enabled() == [true, false])
    menu.performActionForItem(at: 0)
    #expect(levels() == [nil, 2, 1, nil] && enabled() == [false, true])
    view.doCommand(by: #selector(NSResponder.insertTab))
    #expect(levels() == [nil, 2, 1, nil] && view.string == body.text)
    view.doCommand(by: #selector(NSResponder.insertBacktab))
    #expect(levels() == [nil, 1, nil, nil])
    view.doCommand(by: #selector(NSResponder.insertTab))
    #expect(levels() == [nil, 2, 1, nil])
    // One Undo and one Redo step. The test runs in one event, whose changes AppKit joins.
    let undo = try #require(view.undoManager)
    undo.removeAllActions()
    menu.performActionForItem(at: 1)
    #expect(levels() == [nil, 1, nil, nil])
    undo.undo()
    #expect(levels() == [nil, 2, 1, nil] && !undo.canUndo)
    undo.redo()
    #expect(levels() == [nil, 1, nil, nil])
    undo.undo()
    // The body needs focus and an editable document.
    window.key = false
    #expect(enabled() == [false, false])
    window.key = true
    host.editor.lock(true)
    #expect(enabled() == [false, false])
    host.editor.lock(false)
  }

  @Test @MainActor func reopenedDocumentShowsItsFormatAndWholeListNumbers() async throws {
    var body = MessageBlock.paragraphs(Array(repeating: "Item", count: 100).joined(separator: "\n"))
    for index in body.indices {
      body[index].kind = .numbered
      body[index].spans?[0].marks = [.bold]
    }
    let host = TestHost(body)
    // Mounting tells the format bar after the view update.
    for _ in 0..<1000 where host.editor.format.kind == .paragraph { await Task.yield() }
    #expect(host.editor.format.kind == .numbered && host.editor.format.marks == [.bold])
    let view = host.editor.view
    let marker = try #require(view.markers.last)
    let attributes = try #require(view.textStorage).attributes(
      at: marker.offset, effectiveRange: nil)
    let font = try #require(attributes[.font] as? NSFont)
    let style = try #require(attributes[.paragraphStyle] as? NSParagraphStyle)
    let width = NSAttributedString(string: marker.text, attributes: [.font: font]).size().width
    #expect(marker.text == "100." && style.headIndent >= width + 6)
  }

  @Test @MainActor func composedPastedAndDeletedTextKeepsTheBlocksAroundIt() throws {
    let host = TestHost()
    let (editor, view) = (host.editor, host.editor.view)
    let window = NSWindow()
    window.contentView = view
    func reset(_ body: [MessageBlock], select range: NSRange) {
      host.document = body
      editor.replace(body: body, caret: 0)
      view.setSelectedRange(range)
    }
    var start = MessageBlock.paragraphs("ab\nTitle")
    start[0].spans?[0].marks = [.bold]
    start[1].kind = .heading1
    // A dead key marks text before it commits, and the commit replaces the mark.
    reset(start, select: NSRange(location: 2, length: 0))
    view.setMarkedText(
      "´", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(view.hasMarkedText() && host.document == start)
    view.insertText("é", replacementRange: view.markedRange())
    #expect(host.document.map(\.kind) == [.paragraph, .heading1])
    #expect(host.document[0].spans?.map(\.text) == ["abé"])
    #expect(host.document[0].spans?.first?.marks == [.bold])
    // A cancelled composition removes the text it replaced, and the next edit starts afresh.
    reset(start, select: NSRange(location: 3, length: 5))
    let none = NSRange(location: NSNotFound, length: 0)
    view.setMarkedText(
      "n", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
    view.setMarkedText(
      "", selectedRange: NSRange(location: 0, length: 0), replacementRange: none)
    #expect(view.string == "ab\n" && host.document.text == view.string)
    view.setSelectedRange(NSRange(location: 0, length: 0))
    view.insertText("x", replacementRange: view.selectedRange())
    #expect(host.document.map(\.kind) == [.paragraph, .heading1])
    #expect(host.document[0].spans?.map(\.text) == ["xab"])
    // A style chosen at the caret survives a composition that a click ends.
    reset(MessageBlock.paragraphs("ab"), select: NSRange(location: 2, length: 0))
    editor.toggle(.italic)
    view.setMarkedText(
      "c", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
    view.unmarkText()
    #expect(host.document[0].spans?.map(\.marks) == [nil, [.italic]])
    // The format bar shows the style that typing uses, also after a deletion.
    reset(MessageBlock.paragraphs("ab"), select: NSRange(location: 2, length: 0))
    editor.toggle(.bold)
    view.deleteBackward(nil)
    #expect(view.string == "a" && host.editor.format.marks.isEmpty)
    view.insertText("x", replacementRange: view.selectedRange())
    #expect(host.document[0].spans?.map(\.text) == ["ax"])
    // The first pasted line takes the kind of the block it replaces.
    reset(start, select: NSRange(location: 3, length: 5))
    view.insertText("A\r\nB", replacementRange: view.selectedRange())
    #expect(view.string == "ab\nA\nB" && host.document.text == view.string)
    #expect(host.document.map(\.kind) == [.paragraph, .heading1, .paragraph])
    // A pasted image character has no image, also when a mark combines with it.
    reset(MessageBlock.paragraphs("ab"), select: NSRange(location: 2, length: 0))
    view.insertText("c\u{fffc}\u{301}", replacementRange: view.selectedRange())
    #expect(!view.string.unicodeScalars.contains("\u{fffc}"))
    #expect(host.document.text.utf8.elementsEqual(view.string.utf8) && !host.refused)
    // Deleting a whole line keeps the kind of the next one.
    reset(start, select: NSRange(location: 0, length: 3))
    view.deleteBackward(nil)
    #expect(host.document.map(\.kind) == [.heading1] && view.string == "Title")
    // Delete before a list item's text removes its marker, and keeps its text.
    var item = MessageBlock.paragraphs("Item")
    item[0].kind = .bulleted
    reset(item, select: NSRange(location: 0, length: 0))
    view.doCommand(by: #selector(NSResponder.deleteBackward))
    #expect(host.document.map(\.kind) == [.paragraph] && view.string == "Item")
  }

  @Test @MainActor func slashCommandPreservesIdenticalLinkedSuffixThroughUndo() throws {
    var body = MessageBlock.paragraphs("1")
    body[0].spans?[0].link = "https://example.org/one"
    let host = TestHost(body)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 440, height: 500),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let editor = host.editor
    window.contentView = editor.view
    for (offset, character) in ["/", "1"].enumerated() {
      editor.view.string = editor.text.prefix(offset) + character + editor.text.dropFirst(offset)
      editor.changed(replacing: NSRange(location: offset, length: 0))
    }
    let undo = try #require(editor.view.undoManager)
    undo.removeAllActions()
    let previous = host.document
    let query = try #require(SlashQuery(previous, selection: 2..<2))
    host.edit { try query.apply(to: &$0, kind: .heading1) }
    editor.replace(body: previous, caret: 0)
    #expect(host.document[0].spans == body[0].spans)
    undo.undo()
    #expect(editor.text == "/11")
    #expect(host.document[0].spans?.last == body[0].spans?.first)
  }

  @Test @MainActor func macBodyReturnsToTheTextSizeWhenDisplayOptionsChange() throws {
    let host = TestHost()
    let body = host.editor.view
    let font = try #require(body.font)
    // The frames' 15pt at the default text size.
    if NSFont.preferredFont(forTextStyle: .body).pointSize == NSFont.systemFontSize {
      #expect(font.pointSize == 15)
    }
    body.font = .systemFont(ofSize: font.pointSize + 5)
    NSWorkspace.shared.notificationCenter.post(
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    #expect(body.font == font)
  }
#else
  @Test @MainActor func formatControlsFollowTheMobileEditorAndItsUndo() throws {
    let host = TestHost()
    let (editor, view) = (host.editor, host.editor.view)
    // The keyboard asks the delegate before it inserts, which `insertText` alone does not.
    func type(_ text: String) {
      let range = NSValue(range: view.selectedRange)
      if view.delegate?.textView?(
        view, shouldChangeTextInRanges: [range], replacementText: text) == true
      {
        view.insertText(text)
      }
    }
    type("Plans ")
    editor.toggle(.bold)
    #expect(host.editor.format.marks == [.bold])
    type("now")
    #expect(host.document[0].spans?.map(\.text) == ["Plans ", "now"])
    #expect(host.document[0].spans?.last?.marks == [.bold])
    type("\n")
    editor.choose(.bulleted)
    type("First")
    type("\n")
    #expect(host.document.map(\.kind) == [.paragraph, .bulleted, .bulleted])
    // Return in an empty item ends the list without adding a line.
    type("\n")
    #expect(host.document.map(\.kind) == [.paragraph, .bulleted, .paragraph])
    view.selectedRange = NSRange(location: 0, length: 5)
    let plain = host.document
    let undo = try #require(view.undoManager)
    undo.removeAllActions()
    editor.toggle(.italic)
    #expect(host.editor.format.marks == [.italic] && host.document != plain)
    undo.undo()
    #expect(host.document == plain)
    let link = try #require(host.editor.format.link)
    editor.link(link, of: plain, text: "Plan", to: "https://example.org/")
    #expect(view.text == "Plan now\nFirst\n")
    #expect(host.document[0].spans?.first?.link == "https://example.org/")
  }
#endif
