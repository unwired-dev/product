import MailDomain
import MailEngine
import SwiftUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Keep the same native text system, selection and Undo stack through layout changes.
final class BodyEditor: NSObject {
  private weak var model: ComposerModel?
  #if os(macOS)
    let view = DraftTextView()
    /// The style of the next typed text, after a command at the caret or a new line.
    private var pending: Draft.Span?
    private var replacement: (range: NSRange, style: Draft.Span)?
    var text: String { view.string }
    var selectionEnd: Int? { view.hasMarkedText() ? nil : NSMaxRange(view.selectedRange()) }
  #else
    let view = DraftTextView()
    private var typedSlash = false
    private var replacementRange: NSRange?
    var text: String { view.text }
    var selectionEnd: Int? { view.markedTextRange == nil ? NSMaxRange(view.selectedRange) : nil }
  #endif
  var selection: Range<Int>? {
    guard mounted, selectionEnd != nil else { return nil }
    #if os(macOS)
      let range = view.selectedRange()
    #else
      let range = view.selectedRange
    #endif
    guard range.location != NSNotFound else { return nil }
    return range.location..<NSMaxRange(range)
  }
  private(set) var mounted = false
  var finalText: String? { mounted && selectionEnd != nil ? text : nil }

  init(_ model: ComposerModel) {
    self.model = model
    super.init()
    #if os(macOS)
      view.isRichText = false
      view.importsGraphics = false
      view.allowsUndo = true
      view.isAutomaticLinkDetectionEnabled = false
      view.drawsBackground = false
      view.textContainerInset = .zero
      view.textContainer?.lineFragmentPadding = 0
      view.string = model.draft.body.text
    #else
      view.allowsEditingTextAttributes = false
      view.dataDetectorTypes = []
      view.isScrollEnabled = false
      view.model = model
      view.backgroundColor = .clear
      view.font = .preferredFont(forTextStyle: .body)
      view.adjustsFontForContentSizeCategory = true
      view.text = model.draft.body.text
    #endif
    view.isEditable = model.draft.body.supportsNativeEditing
    view.delegate = self
    #if os(macOS)
      render()
      // AppKit has no Dynamic Type notification of its own; text size changes post this one.
      // So do Reduce Motion, Increase Contrast and Reduce Transparency.
      NSWorkspace.shared.notificationCenter.addObserver(
        self, selector: #selector(render),
        name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    #endif
  }

  func mount() {
    mounted = true
    #if os(macOS)
      // SwiftUI mounts the view while it updates, when the format bar must not change.
      Task { track() }
    #endif
  }
  func unmount() {
    #if os(iOS)
      model?.slash = nil
    #endif
    mounted = false
    if model?.mobileOwner?.composer !== model { model?.tearDown() }
  }
  func lock(_ locked: Bool) {
    #if os(iOS)
      if locked { model?.slash = nil }
    #endif
    view.isEditable = !locked && model?.draft.body.supportsNativeEditing == true
  }

  func changed(replacing range: NSRange? = nil) {
    guard mounted, let model else {
      model?.assistance?.cancel()
      return
    }
    // Invalidate before validation. A rejected paste can be undone before
    // the next view update and must not revive the discarded suggestion.
    if let assistance = model.assistance, !text.utf8.elementsEqual(model.draft.body.text.utf8) {
      assistance.draftChanged(bodyChanged: true)
    }
    // Marked text invalidates the suggestion, but belongs to the keyboard until committed.
    guard selectionEnd != nil else { return }
    let undo = view.undoManager
    if undo?.isUndoing != true && undo?.isRedoing != true {
      let previous = model.draft.body
      #if os(macOS)
        let style = replacement?.style ?? Draft.Span("")
        model.edit { $0.body = try $0.body.typing(text, replacing: range, style: style) }
      #else
        model.edit { $0.body = try $0.body.editing(text, replacing: range) }
      #endif
      if model.draft.body != previous { undoBody(previous) }
    }
    #if os(macOS)
      render()
    #endif
    view.invalidateIntrinsicContentSize()
  }

  // The text system reverses the characters. Pair it with the original semantic runs.
  private func undoBody(_ previous: [Draft.Block]) {
    view.undoManager?.registerUndo(withTarget: self) { editor in
      guard let model = editor.model, editor.mounted else { return }
      editor.undoBody(model.draft.body)
      model.edit { $0.body = previous }
      #if os(macOS)
        editor.render()
      #endif
    }
  }

  func replace(body: [Draft.Block], subject: String? = nil, caret: Int) {
    guard let model else { return }
    let previous = selectionEnd ?? 0
    view.undoManager?.registerUndo(withTarget: self) { editor in
      guard let model = editor.model, !model.busy, !model.closed, editor.mounted else { return }
      let current = model.draft
      model.edit {
        $0.body = body
        if let subject { $0.subject = subject }
      }
      editor.replace(
        body: current.body, subject: subject == nil ? nil : current.subject, caret: previous)
    }
    let range = NSRange(location: caret, length: 0)
    #if os(macOS)
      view.string = model.draft.body.text
      view.setSelectedRange(range)
      render()
    #else
      view.text = model.draft.body.text
      view.selectedRange = range
    #endif
    view.invalidateIntrinsicContentSize()
  }
}

#if os(macOS)
  extension BodyEditor: NSTextViewDelegate {
    func textView(
      _ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?
    ) -> Bool {
      guard let model, let text, let target = Range(range), textView.undoManager?.isUndoing != true,
        textView.undoManager?.isRedoing != true
      else { return true }
      // The Draft has no marked text yet, so its commit replaces what its first keystroke did.
      // AppKit can drop the mark before it asks about the commit.
      if replacement != nil, current == nil { return true }
      // The Draft stores one kind of line break, and a pasted image character has no image.
      let plain = text.replacing("\r\n", with: "\n").replacing("\r", with: "\n")
        .replacing(scalar: "\u{fffc}", with: "")
      if !plain.utf8.elementsEqual(text.utf8) {
        textView.insertText(plain, replacementRange: range)
        return false
      }
      let body = model.draft.body
      // Return in an empty list item or quote line ends it.
      if text == "\n", range.length == 0, let index = body.blocks(in: target).first,
        body.lines[index].isEmpty, body[index].kind.isList || body[index].kind == .quote
      {
        choose(.paragraph)
        return false
      }
      replacement = (range, pending ?? body.typingStyle(at: target))
      return true
    }

    func textDidChange(_ notification: Notification) {
      let typed = replacement
      // The format bar then follows the text, not the style chosen before it.
      if !view.hasMarkedText() { pending = nil }
      changed(replacing: typed?.range)
      if view.hasMarkedText() { return }
      replacement = nil
      // A new line has no text to take its style from.
      if var style = typed?.style, let model, let selection, selection.isEmpty,
        let index = model.draft.body.blocks(in: selection).first,
        model.draft.body.lines[index].isEmpty
      {
        style.link = nil
        pending = style
        track()
      }
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      // Ending a composition by a click removes its text and types it again in the same style.
      if replacement == nil { pending = nil }
      track()
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      // Delete before a list item's text removes its marker.
      if selector == #selector(NSResponder.deleteBackward), let body = current, let selection,
        selection.isEmpty, let index = body.blocks(in: selection).first, body[index].kind.isList,
        body.lines[index].lowerBound == selection.lowerBound
      {
        choose(.paragraph)
        return true
      }
      guard selector == #selector(NSResponder.cancelOperation), let model else { return false }
      if model.cancelWriting() { return true }
      guard model.placement(compact: false) == .dock else { return false }
      Task { await model.perform(.close) }
      return true
    }

    /// The Draft's body, while the view shows the same text, so that offsets mean the same in both.
    private var current: [Draft.Block]? {
      guard let body = model?.draft.body, text.utf8.elementsEqual(body.text.utf8) else {
        return nil
      }
      return body
    }

    /// Adds or removes a mark on the selected text, or on the text typed next.
    func toggle(_ mark: Draft.Span.Mark) {
      guard let body = current, let selection, view.isEditable else { return }
      if selection.isEmpty {
        var style = pending ?? body.typingStyle(at: selection)
        style.set(mark, on: style.marks?.contains(mark) != true)
        pending = style
        track()
      } else {
        format(body.toggling(mark, in: selection))
      }
    }

    /// Gives the selected blocks a kind.
    func choose(_ kind: Draft.Block.Kind) {
      guard let body = current, let selection, view.isEditable else { return }
      format(body.setting(kind, in: selection))
    }

    /// Gives the selected blocks a kind, or makes them body text when they all have it.
    func toggle(_ kind: Draft.Block.Kind) {
      guard let body = current, let selection, view.isEditable else { return }
      format(body.toggling(kind, in: selection))
    }

    /// Selects a link's text, which the body then marks while the Link Editor has focus.
    func show(_ link: DraftLink) {
      view.setSelectedRange(NSRange(link.range))
      view.scrollRangeToVisible(view.selectedRange())
    }

    /// The first line of the selection, in the view.
    var selectedRect: CGRect {
      guard let layout = view.layoutManager, let container = view.textContainer else {
        return .zero
      }
      let glyphs = layout.glyphRange(
        forCharacterRange: view.selectedRange(), actualCharacterRange: nil)
      var rect = CGRect.zero
      layout.enumerateEnclosingRects(
        forGlyphRange: glyphs, withinSelectedGlyphRange: glyphs, in: container
      ) { line, stop in
        rect = line
        stop.pointee = true
      }
      return rect
    }

    /// Changes a link of `source`, the body its editor opened on.
    func link(_ link: DraftLink, of source: [Draft.Block], text: String, to destination: String?) {
      guard let model, view.isEditable, current == source else { return }
      model.edit { $0.body = try $0.body.linking(link, text: text, to: destination) }
      guard model.draft.body != source else { return }
      replace(body: source, caret: link.range.lowerBound + text.utf16.count)
    }

    private func format(_ body: [Draft.Block]) {
      guard let model, body != model.draft.body else { return }
      let previous = model.draft.body
      view.breakUndoCoalescing()
      model.edit { $0.body = body }
      guard model.draft.body != previous else { return }
      undoBody(previous)
      render()
    }

    /// Tells the format bar what the selection holds.
    private func track() {
      guard let model, let selection, let body = current else { return }
      var format = ComposerModel.BodyFormat()
      format.marks = pending.map { Set($0.marks ?? []) } ?? body.marks(in: selection)
      format.kind = body.blocks(in: selection).first.map { body[$0].kind } ?? .paragraph
      format.link = body.link(at: selection)
      if !selection.isEmpty, let indices = Range(NSRange(selection), in: text) {
        format.text = hasVisibleText(String(text[indices]))
      }
      if model.format != format { model.format = format }
    }

    /// Draws the body's semantic styles in the plain text view, which never stores them itself.
    @objc private func render() {
      guard let body = current, let storage = view.textStorage else { return }
      let markers = body.listNumbers.map { $0 == 0 ? "•" : "\($0)." }
      // The widest marker and its space fit in the indent.
      let indent = zip(body, markers).reduce(DraftTextView.listIndent) { widest, item in
        guard item.0.kind.isList else { return widest }
        let font = font(item.0.kind, marks: Set(item.0.spans?.first?.marks ?? []))
        let width = NSAttributedString(string: item.1, attributes: [.font: font]).size().width
        return max(widest, ceil(width) + DraftTextView.markerGap)
      }
      storage.beginEditing()
      for (index, line) in body.lines.enumerated() {
        let block = body[index]
        // An empty line between two written lines is the gap between paragraphs.
        let gap =
          line.isEmpty && block.kind == .paragraph && index > 0 && index + 1 < body.count
          && body[index - 1].spans?.isEmpty == false && body[index + 1].spans?.isEmpty == false
        let end = min(line.upperBound + 1, storage.length)
        storage.setAttributes(
          attributes(block, gap: gap, indent: indent), range: NSRange(line.lowerBound..<end))
        var start = line.lowerBound
        for span in block.spans ?? [] {
          let next = start + span.text.utf16.count
          if span.marks != nil || span.link != nil {
            storage.addAttributes(attributes(block, span), range: NSRange(start..<next))
          }
          start = next
        }
      }
      storage.endEditing()
      view.markers = zip(body.lines, body).enumerated().compactMap { index, item in
        guard item.1.kind.isList else { return nil }
        return (item.0.lowerBound, markers[index])
      }
      // The line after the last newline has no text and takes the typing attributes.
      if let last = body.last, last.spans?.isEmpty == true {
        view.typingAttributes = attributes(last, gap: false, indent: indent)
      }
      view.needsDisplay = true
      view.invalidateIntrinsicContentSize()
      track()
    }

    /// The frames' sizes are for the default text size, and scale as macOS scales the body style.
    private var scale: CGFloat {
      NSFont.preferredFont(forTextStyle: .body).pointSize / NSFont.systemFontSize
    }

    private func attributes(_ block: Draft.Block, gap: Bool, indent: CGFloat)
      -> [NSAttributedString.Key: Any]
    {
      let window = model?.placement(compact: false) == .window
      let line = scale * (gap ? (window ? 14 : 12) : lineHeight(block.kind))
      let font = font(block.kind, marks: [])
      let style = NSMutableParagraphStyle()
      style.minimumLineHeight = line
      style.maximumLineHeight = line
      if block.kind.isList {
        let indent = indent * CGFloat((block.indent ?? 0) + 1)
        style.firstLineHeadIndent = indent
        style.headIndent = indent
      }
      switch block.align {
      case .center: style.alignment = .center
      case .right: style.alignment = .right
      case .justify: style.alignment = .justified
      case nil: break
      }
      return [
        .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
        // AppKit puts the space a line height adds above the text. The frames center the text.
        .baselineOffset: gap ? 0 : max(0, (line - font.ascender + font.descender) / 2),
      ]
    }

    private func attributes(_ block: Draft.Block, _ span: Draft.Span) -> [NSAttributedString.Key:
      Any]
    {
      let marks = Set(span.marks ?? [])
      var result: [NSAttributedString.Key: Any] = [.font: font(block.kind, marks: marks)]
      if marks.contains(.underline) || span.link != nil {
        result[.underlineStyle] = NSUnderlineStyle.single.rawValue
      }
      if marks.contains(.strikethrough) {
        result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
      }
      return result
    }

    private func lineHeight(_ kind: Draft.Block.Kind) -> CGFloat {
      switch kind {
      case .heading1: 34
      case .heading2: 30
      case .heading3: 28
      default: 22
      }
    }

    private func font(_ kind: Draft.Block.Kind, marks: Set<Draft.Span.Mark>) -> NSFont {
      let (points, weight): (CGFloat, NSFont.Weight) =
        switch kind {
        case .heading1: (26, .bold)
        case .heading2: (22, .bold)
        case .heading3: (19, .semibold)
        default: (15, .regular)
        }
      let size = scale * points
      let bold = marks.contains(.bold) ? NSFont.Weight.bold : weight
      let font =
        kind == .code || marks.contains(.code)
        ? NSFont.monospacedSystemFont(ofSize: size, weight: bold)
        : NSFont.systemFont(ofSize: size, weight: bold)
      guard kind == .quote || marks.contains(.italic) else { return font }
      let italic = font.fontDescriptor.withSymbolicTraits(
        font.fontDescriptor.symbolicTraits.union(.italic))
      return NSFont(descriptor: italic, size: size) ?? font
    }
  }

  final class DraftTextView: NSTextView {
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
          string: marker.text, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        let size = text.size()
        text.draw(
          at: NSPoint(
            x: line.minX + (style?.headIndent ?? Self.listIndent) - size.width - Self.markerGap,
            y: line.minY + (line.height - size.height) / 2))
      }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let marks: [String: Draft.Span.Mark] = ["b": .bold, "i": .italic, "u": .underline]
      guard window?.firstResponder === self,
        event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
          == .command,
        let mark = marks[event.charactersIgnoringModifiers?.lowercased() ?? ""]
      else { return super.performKeyEquivalent(with: event) }
      (delegate as? BodyEditor)?.toggle(mark)
      return true
    }
  }

  struct NativeBody: NSViewRepresentable {
    let editor: BodyEditor
    let label: String
    /// The visible part of the page, so that a click below the text also places the caret.
    let minHeight: CGFloat
    func makeCoordinator() -> BodyEditor { editor }
    func makeNSView(context: Context) -> NSTextView {
      editor.mount()
      return editor.view
    }
    func updateNSView(_ view: NSTextView, context: Context) { view.setAccessibilityLabel(label) }
    static func dismantleNSView(_ view: NSTextView, coordinator: BodyEditor) {
      coordinator.unmount()
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize?
    {
      guard let width = proposal.width, let container = nsView.textContainer,
        let layout = nsView.layoutManager
      else { return nil }
      container.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
      layout.ensureLayout(for: container)
      return CGSize(width: width, height: max(minHeight, layout.usedRect(for: container).height))
    }
  }
#else
  final class DraftTextView: UITextView {
    weak var model: ComposerModel?

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let menu = model?.slash, let end = selectedTextRange?.end else { return }
      let caret = caretRect(for: end)
      guard caret.height > 0, menu.caret != caret else { return }
      Task { [weak self] in
        guard let model = self?.model, model.slash?.query == menu.query else { return }
        model.slash?.caret = caret
      }
    }

    override var keyCommands: [UIKeyCommand]? {
      guard model?.slash != nil, markedTextRange == nil else { return super.keyCommands }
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
      guard let model, let menu = model.slash, markedTextRange == nil else { return }
      switch command.input {
      case "\t", "\r": model.selectSlash(menu, id: menu.choice)
      case UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow:
        let step = command.input == UIKeyCommand.inputUpArrow ? -1 : 1
        let index = menu.rows.firstIndex { $0.id == menu.choice } ?? 0
        let next = menu.rows[min(menu.rows.count - 1, max(0, index + step))]
        model.slash?.highlight = next.id
        if let catalog = model.mobileOwner?.catalog {
          AccessibilityNotification.Announcement(next.announcement(catalog)).post()
        }
      default: model.slash = nil
      }
    }
  }

  extension BodyEditor: UITextViewDelegate {
    func textView(
      _ textView: UITextView, shouldChangeTextInRanges ranges: [NSValue],
      replacementText text: String
    ) -> Bool {
      typedSlash = text == "/" && ranges.count == 1
      replacementRange = nil
      if let model, let menu = model.slash, textView.markedTextRange == nil,
        text == "\n" || text == "\t"
      {
        model.selectSlash(menu, id: menu.choice)
        return false
      }
      if ranges.count == 1, typedSlash || model?.slash != nil {
        replacementRange = ranges.first?.rangeValue
      }
      return true
    }

    func textViewDidChange(_ textView: UITextView) {
      changed(replacing: replacementRange)
      defer {
        typedSlash = false
        replacementRange = nil
      }
      guard typedSlash || model?.slash != nil else { return }
      guard let model, let catalog = model.mobileOwner?.catalog, let selection,
        let end = textView.selectedTextRange?.end,
        textView.isFirstResponder, textView.undoManager?.isUndoing != true,
        textView.undoManager?.isRedoing != true,
        text.utf8.elementsEqual(model.draft.body.text.utf8),
        let query = SlashQuery(model.draft.body, selection: selection),
        (typedSlash && query.text.isEmpty)
          || model.slash?.query.range.lowerBound == query.range.lowerBound
      else { model?.slash = nil; return }
      model.slash = SlashMenu(
        query, writing: model.writingCommands(removing: query), catalog: catalog,
        caret: textView.caretRect(for: end))
      if typedSlash && query.text.isEmpty {
        AccessibilityNotification.Announcement(catalog.text("drafts.slashMenu.title")).post()
      }
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
      if let selection, !selection.isEmpty, let indices = Range(NSRange(selection), in: text) {
        model?.selectedText = hasVisibleText(String(text[indices]))
      } else {
        model?.selectedText = nil
      }
      guard let model, let menu = model.slash,
        text.utf8.elementsEqual(model.draft.body.text.utf8)
      else { return }
      let caret = menu.query.range.upperBound
      if selection != caret..<caret { model.slash = nil }
    }

    func textViewDidBeginEditing(_ textView: UITextView) { model?.editingBody = true }

    func textViewDidEndEditing(_ textView: UITextView) {
      model?.editingBody = false
      model?.slash = nil
    }
  }

  struct NativeBody: UIViewRepresentable {
    let editor: BodyEditor
    let label: String
    func makeCoordinator() -> BodyEditor { editor }
    func makeUIView(context: Context) -> UITextView {
      editor.mount()
      return editor.view
    }
    func updateUIView(_ view: UITextView, context: Context) { view.accessibilityLabel = label }
    static func dismantleUIView(_ view: UITextView, coordinator: BodyEditor) {
      coordinator.unmount()
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize?
    {
      guard let width = proposal.width else { return nil }
      return uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    }
  }
#endif
