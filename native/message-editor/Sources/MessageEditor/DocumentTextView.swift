import MessageDocument
import SwiftUI

#if os(macOS)
  import AppKit

  /// Passes the text view's callbacks on, so that they stay out of the editor's interface.
  final class TextViewDelegate: NSObject, NSTextViewDelegate {
    weak var editor: DocumentEditor?

    func textView(
      _ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?
    ) -> Bool {
      guard let editor, let text else { return true }
      return editor.changes(range, to: text)
    }

    func textDidChange(_ notification: Notification) { editor?.typed() }

    func textViewDidChangeSelection(_ notification: Notification) { editor?.selectionChanged() }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      editor?.handles(selector) == true
    }
  }

  /// The Format menu's list commands, which reach the focused body through the responder chain.
  @MainActor @objc public protocol ListIndentCommands {
    func increaseIndent(_ sender: Any?)
    func decreaseIndent(_ sender: Any?)
  }

  final class DocumentTextView: NSTextView, ListIndentCommands {
    weak var editor: DocumentEditor?
    let ink = NSColor.labelColor
    static let listIndent: CGFloat = 24
    /// The space between a marker and its text.
    static let markerGap: CGFloat = 6
    /// The first character of each list item and what it shows before its text.
    var markers = [(offset: Int, text: String)]()
    private var unmarking = false

    /// Cancelling a composition changes the text, but AppKit reports only the question before it.
    override func setMarkedText(
      _ string: Any, selectedRange: NSRange, replacementRange: NSRange
    ) {
      super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
      if !hasMarkedText(), !unmarking { didChangeText() }
    }

    /// AppKit clears the marked text and types it again, which is one change.
    override func unmarkText() {
      unmarking = true
      super.unmarkText()
      unmarking = false
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard !markers.isEmpty, let layoutManager, let storage = textStorage else { return }
      for marker in markers {
        // The text's first line, or the empty line after the last newline.
        let last = marker.offset >= storage.length
        let glyph = layoutManager.glyphIndexForCharacter(at: marker.offset)
        let line =
          last
          ? layoutManager.extraLineFragmentRect
          : layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        guard line.intersects(dirtyRect) else { continue }
        let attributes =
          last ? typingAttributes : storage.attributes(at: marker.offset, effectiveRange: nil)
        let style = attributes[.paragraphStyle] as? NSParagraphStyle
        let font = attributes[.font] as? NSFont ?? .systemFont(ofSize: 15)
        let text = NSAttributedString(
          string: marker.text, attributes: [.font: font, .foregroundColor: ink])
        let size = text.size()
        text.draw(
          at: NSPoint(
            x: line.minX + (style?.headIndent ?? Self.listIndent) - size.width - Self.markerGap,
            y: line.minY + (line.height - size.height) / 2))
      }
    }

    func increaseIndent(_ sender: Any?) { editor?.indent(by: 1) }
    func decreaseIndent(_ sender: Any?) { editor?.indent(by: -1) }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
      let step: Int
      switch item.action {
      case #selector(increaseIndent): step = 1
      case #selector(decreaseIndent): step = -1
      default: return super.validateMenuItem(item)
      }
      // A sheet or popover in front of the composer leaves the body in the chain without focus.
      return window?.isKeyWindow == true && editor?.indented(by: step) != nil
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let marks: [String: MessageSpan.Mark] = ["b": .bold, "i": .italic, "u": .underline]
      guard window?.firstResponder === self,
        event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
          == .command,
        let mark = marks[event.charactersIgnoringModifiers?.lowercased() ?? ""]
      else { return super.performKeyEquivalent(with: event) }
      editor?.toggle(mark)
      return true
    }
  }
#else
  import UIKit

  /// Passes the text view's callbacks on, so that they stay out of the editor's interface.
  final class TextViewDelegate: NSObject, UITextViewDelegate {
    weak var editor: DocumentEditor?

    func textView(
      _ textView: UITextView, shouldChangeTextInRanges ranges: [NSValue],
      replacementText text: String
    ) -> Bool { editor?.changes(ranges, to: text) ?? true }

    func textViewDidChange(_ textView: UITextView) { editor?.textDidChange() }

    func textViewDidChangeSelection(_ textView: UITextView) { editor?.selectionChanged() }

    func textViewDidBeginEditing(_ textView: UITextView) { editor?.focusChanged(true) }

    func textViewDidEndEditing(_ textView: UITextView) { editor?.focusChanged(false) }
  }

  final class DocumentTextView: UITextView {
    static let listIndent: CGFloat = 24
    static let markerGap: CGFloat = 6
    weak var editor: DocumentEditor?
    var ink = UIColor.label
    /// The first character of each list item and what it shows before its text.
    var markers = [(offset: Int, text: String)]()

    override func deleteBackward() {
      if editor?.deletesMarker() != true { super.deleteBackward() }
    }

    override func draw(_ rect: CGRect) {
      super.draw(rect)
      for marker in markers {
        guard let start = position(from: beginningOfDocument, offset: marker.offset) else {
          continue
        }
        let last = marker.offset >= textStorage.length
        let attributes =
          last ? typingAttributes : textStorage.attributes(at: marker.offset, effectiveRange: nil)
        let font = attributes[.font] as? UIFont ?? .preferredFont(forTextStyle: .body)
        let text = NSAttributedString(
          string: marker.text, attributes: [.font: font, .foregroundColor: ink])
        let size = text.size()
        let caret = caretRect(for: start)
        text.draw(
          at: CGPoint(x: caret.minX - size.width - Self.markerGap, y: caret.midY - size.height / 2))
      }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      if !markers.isEmpty { setNeedsDisplay() }
      guard let menu = editor?.slash, let end = selectedTextRange?.end else { return }
      let caret = caretRect(for: end)
      guard caret.height > 0, menu.caret != caret else { return }
      Task { [weak self] in
        guard let editor = self?.editor, editor.slash?.query == menu.query else { return }
        editor.slash?.caret = caret
      }
    }

    override var keyCommands: [UIKeyCommand]? {
      guard editor?.slash != nil, markedTextRange == nil else { return super.keyCommands }
      return [
        UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow,
        UIKeyCommand.inputEscape, ".", "\t", "\r",
      ].map { input in
        let command = UIKeyCommand(
          input: input, modifierFlags: input == "." ? .command : [],
          action: #selector(handleSlash))
        command.wantsPriorityOverSystemBehavior = true
        return command
      }
    }

    @objc private func handleSlash(_ command: UIKeyCommand) {
      guard let editor, let menu = editor.slash, markedTextRange == nil else { return }
      switch command.input {
      case "\t", "\r": editor.selectSlash(menu, id: menu.choice)
      case UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow:
        let step = command.input == UIKeyCommand.inputUpArrow ? -1 : 1
        let index = menu.rows.firstIndex { $0.id == menu.choice } ?? 0
        let next = menu.rows[min(menu.rows.count - 1, max(0, index + step))]
        editor.slash?.highlight = next.id
        AccessibilityNotification.Announcement(next.announcement).post()
      default: editor.slash = nil
      }
    }
  }
#endif
