import MessageDocument
import SwiftUI

#if os(macOS)
  import AppKit

  private typealias PlatformFont = NSFont
#else
  import UIKit

  private typealias PlatformFont = UIFont
#endif

/// Holds the document that a `DocumentEditor` shows. The editor has no copy of it: it reads
/// `document` and reports each change through `edit`.
public protocol DocumentEditorHost: AnyObject {
  var document: [MessageBlock] { get }
  /// Stores a change. The document stays as it is when it is closed or `change` throws.
  func edit(_ change: @MainActor (inout [MessageBlock]) throws -> Void)
  /// Whether Undo may put back a document that was replaced as a whole.
  var allowsUndo: Bool { get }
  /// The text view changed. The document does not have the change yet, and can still refuse it.
  func textChanged()
  /// SwiftUI removed the editor's view.
  func unmounted()
  /// The height of an empty line between two paragraphs, at the default text size.
  var paragraphGap: CGFloat { get }
  #if os(macOS)
    /// Escape was pressed. Returns whether the host used it.
    func escape() -> Bool
  #else
    /// What the slash menu offers for the text after the slash, or nil when it must not open.
    func slashMenu(for query: SlashQuery) -> (title: String, commands: [SlashMenu.Command])?
    /// Runs the chosen `SlashMenu.Command.ID.host` command, whose typed text is already removed.
    func run(_ command: String)
  #endif
}

/// The message body's editor. Keeps the same native text system, selection and Undo stack through
/// layout changes. `DocumentView` shows it.
@Observable public final class DocumentEditor: NSObject {
  /// What the selection holds, for the format controls.
  public struct Format: Equatable {
    public var marks = Set<MessageSpan.Mark>()
    public var kind = MessageBlock.Kind.paragraph
    public var link: MessageLink?
    /// Whether the selected text shows. Nil is a caret.
    public var text: Bool?
  }
  public private(set) var format = Format()
  #if os(iOS)
    /// The open Slash Command Menu. Nil closes it.
    public var slash: SlashMenu?
    /// Whether the body has the focus.
    public internal(set) var editing = false
    /// Whether the Format panel takes the keyboard's place on iPhone.
    public private(set) var formatting = false
  #endif

  @ObservationIgnored private(set) weak var host: (any DocumentEditorHost)?
  @ObservationIgnored let view = DocumentTextView()
  @ObservationIgnored private let callbacks = TextViewDelegate()
  /// The style of the next typed text, after a command at the caret or a new line.
  @ObservationIgnored private var pending: MessageSpan?
  @ObservationIgnored private var replacement: (range: NSRange, style: MessageSpan)?
  /// The view's text, which the document may not have yet.
  public var text: String {
    #if os(macOS)
      view.string
    #else
      view.text
    #endif
  }
  /// Nil while an input method composes.
  public var selectionEnd: Int? {
    #if os(macOS)
      view.hasMarkedText() ? nil : NSMaxRange(view.selectedRange())
    #else
      view.markedTextRange == nil ? NSMaxRange(view.selectedRange) : nil
    #endif
  }
  #if os(iOS)
    @ObservationIgnored private var typedSlash = false
    /// iPhone sets the body on a shorter line than iPad.
    @ObservationIgnored var regular = false {
      didSet { if regular != oldValue { render() } }
    }
  #endif
  public var selection: Range<Int>? {
    guard mounted, selectionEnd != nil else { return nil }
    #if os(macOS)
      let range = view.selectedRange()
    #else
      let range = view.selectedRange
    #endif
    guard range.location != NSNotFound else { return nil }
    return range.location..<NSMaxRange(range)
  }
  /// Whether a view shows the editor.
  @ObservationIgnored public private(set) var mounted = false
  /// The text with the last input, or nil while an input method composes or no view shows it.
  public var finalText: String? { mounted && selectionEnd != nil ? text : nil }

  #if os(macOS)
    public init(_ host: any DocumentEditorHost) {
      self.host = host
      super.init()
      start()
    }
  #else
    public init(_ host: any DocumentEditorHost, ink: UIColor) {
      self.host = host
      super.init()
      view.ink = ink
      start()
    }
  #endif

  private func start() {
    let document = host?.document ?? []
    #if os(macOS)
      view.isRichText = false
      view.importsGraphics = false
      view.allowsUndo = true
      view.isAutomaticLinkDetectionEnabled = false
      view.drawsBackground = false
      view.textContainerInset = .zero
      view.textContainer?.lineFragmentPadding = 0
      view.string = document.text
    #else
      view.allowsEditingTextAttributes = false
      view.dataDetectorTypes = []
      view.isScrollEnabled = false
      view.backgroundColor = .clear
      view.textContainerInset = .zero
      view.textContainer.lineFragmentPadding = 0
      view.text = document.text
    #endif
    view.isEditable = document.supportsNativeEditing
    view.editor = self
    callbacks.editor = self
    view.delegate = callbacks
    render()
    #if os(macOS)
      // AppKit has no Dynamic Type notification of its own; text size changes post this one.
      // So do Reduce Motion, Increase Contrast and Reduce Transparency.
      NSWorkspace.shared.notificationCenter.addObserver(
        self, selector: #selector(render),
        name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    #else
      view.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
        [weak self] (_: DocumentTextView, _) in self?.render()
      }
    #endif
  }

  func mount() {
    mounted = true
    // SwiftUI mounts the view while it updates, when the format bar must not change.
    Task { track() }
  }
  func unmount() {
    #if os(iOS)
      slash = nil
    #endif
    mounted = false
    host?.unmounted()
  }
  /// Stops typing while the host saves or closes the document.
  public func lock(_ locked: Bool) {
    #if os(iOS)
      if locked { slash = nil }
    #endif
    view.isEditable = !locked && host?.document.supportsNativeEditing == true
  }

  func changed(replacing range: NSRange? = nil) {
    // Reported before validation, so that the host also knows about text the document refuses.
    host?.textChanged()
    // Marked text belongs to the keyboard until committed.
    guard mounted, let host, selectionEnd != nil else { return }
    let undo = view.undoManager
    if undo?.isUndoing != true && undo?.isRedoing != true {
      let previous = host.document
      let style = replacement?.style ?? MessageSpan("")
      host.edit { $0 = try $0.typing(text, replacing: range, style: style) }
      if host.document != previous { undoBody(previous) }
    }
    render()
    view.invalidateIntrinsicContentSize()
  }

  // The text system reverses the characters. Pair it with the original semantic runs.
  private func undoBody(_ previous: [MessageBlock]) {
    view.undoManager?.registerUndo(withTarget: self) { editor in
      guard let host = editor.host, editor.mounted else { return }
      editor.undoBody(host.document)
      host.edit { $0 = previous }
      editor.render()
    }
  }

  /// Puts a change outside the text on the editor's Undo stack.
  public func registerUndo(_ undo: @escaping @MainActor () -> Void) {
    view.undoManager?.registerUndo(withTarget: self) { _ in undo() }
  }

  /// Shows the document after the host changed it. Undo puts back `body`.
  public func replace(body: [MessageBlock], caret: Int) {
    guard let host else { return }
    let previous = selectionEnd ?? 0
    replace(caret: caret) { [weak self, weak host] in
      guard let self, let host else { return }
      let current = host.document
      host.edit { $0 = body }
      replace(body: current, caret: previous)
    }
  }

  /// Shows the document after the host changed it together with something else. `undo` puts both
  /// back.
  public func replace(caret: Int, undo: @escaping @MainActor () -> Void) {
    guard let host else { return }
    registerUndo { [weak self] in
      guard let self, self.host?.allowsUndo == true, mounted else { return }
      undo()
    }
    let range = NSRange(location: caret, length: 0)
    #if os(macOS)
      view.string = host.document.text
      view.setSelectedRange(range)
    #else
      view.text = host.document.text
      view.selectedRange = range
    #endif
    render()
    view.invalidateIntrinsicContentSize()
  }

  /// The document with the last input, or nil while an input method composes or no view shows it.
  public func finalDocument() throws -> [MessageBlock]? {
    guard let host, let finalText else { return nil }
    return try host.document.editing(finalText)
  }

  /// Notes what a text change replaces. False when the editor made the change itself.
  func changes(_ range: NSRange, to text: String) -> Bool {
    guard let host, let target = Range(range), view.undoManager?.isUndoing != true,
      view.undoManager?.isRedoing != true
    else { return true }
    // The document has no marked text yet, so its commit replaces what its first keystroke did.
    // AppKit can drop the mark before it asks about the commit.
    if replacement != nil, current == nil { return true }
    // The document stores one kind of line break, and a pasted image character has no image.
    var plain = text.replacing("\r\n", with: "\n").replacing("\r", with: "\n")
    plain.unicodeScalars.removeAll { $0 == "\u{fffc}" }
    let body = host.document
    if !plain.utf8.elementsEqual(text.utf8) {
      #if os(macOS)
        view.insertText(plain, replacementRange: range)
      #else
        replacement = (range, pending ?? body.typingStyle(at: target))
        view.selectedRange = range
        view.insertText(plain)
      #endif
      return false
    }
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

  func typed() {
    let typed = replacement
    // The format bar then follows the text, not the style chosen before it.
    if selectionEnd != nil { pending = nil }
    changed(replacing: typed?.range)
    if selectionEnd == nil { return }
    replacement = nil
    // A new line has no text to take its style from.
    if var style = typed?.style, let host, let selection, selection.isEmpty,
      let index = host.document.blocks(in: selection).first,
      host.document.lines[index].isEmpty
    {
      style.link = nil
      pending = style
      track()
    }
  }

  /// Delete before a list item's text removes its marker.
  func deletesMarker() -> Bool {
    guard let body = current, let selection, selection.isEmpty,
      let index = body.blocks(in: selection).first, body[index].kind.isList,
      body.lines[index].lowerBound == selection.lowerBound
    else { return false }
    choose(.paragraph)
    return true
  }

  /// The document, while the view shows the same text, so that offsets mean the same in both.
  var current: [MessageBlock]? {
    guard let body = host?.document, text.utf8.elementsEqual(body.text.utf8) else {
      return nil
    }
    return body
  }

  /// Adds or removes a mark on the selected text, or on the text typed next.
  public func toggle(_ mark: MessageSpan.Mark) {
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
  public func choose(_ kind: MessageBlock.Kind) {
    guard let body = current, let selection, view.isEditable else { return }
    format(body.setting(kind, in: selection))
  }

  /// Gives the selected blocks a kind, or makes them body text when they all have it.
  public func toggle(_ kind: MessageBlock.Kind) {
    guard let body = current, let selection, view.isEditable else { return }
    format(body.toggling(kind, in: selection))
  }

  /// Changes a link of `source`, the body its editor opened on.
  public func link(
    _ link: MessageLink, of source: [MessageBlock], text: String, to destination: String?
  ) {
    guard let host, view.isEditable, current == source else { return }
    host.edit { $0 = try $0.linking(link, text: text, to: destination) }
    guard host.document != source else { return }
    replace(body: source, caret: link.range.lowerBound + text.utf16.count)
  }

  func format(_ body: [MessageBlock]) {
    guard let host, body != host.document else { return }
    let previous = host.document
    #if os(macOS)
      view.breakUndoCoalescing()
    #endif
    host.edit { $0 = body }
    guard host.document != previous else { return }
    undoBody(previous)
    render()
  }

  /// Tells the format bar what the selection holds.
  private func track() {
    guard let selection, let body = current else { return }
    var format = Format()
    format.marks = pending.map { Set($0.marks ?? []) } ?? body.marks(in: selection)
    format.kind = body.blocks(in: selection).first.map { body[$0].kind } ?? .paragraph
    format.link = body.link(at: selection)
    if !selection.isEmpty, let indices = Range(NSRange(selection), in: text) {
      format.text = String(text[indices]).hasVisibleText
    }
    if self.format != format { self.format = format }
  }

  /// Draws the body's semantic styles in the plain text view, which never stores them itself.
  @objc private func render() {
    #if os(macOS)
      guard let storage = view.textStorage else { return }
    #else
      let storage = view.textStorage
    #endif
    guard let body = current else { return }
    let markers = body.listNumbers.map { $0 == 0 ? "•" : "\($0)." }
    // The widest marker and its space fit in the indent.
    let indent = zip(body, markers).reduce(DocumentTextView.listIndent) { widest, item in
      guard item.0.kind.isList else { return widest }
      let font = font(item.0.kind, marks: Set(item.0.spans?.first?.marks ?? []))
      let width = NSAttributedString(string: item.1, attributes: [.font: font]).size().width
      return max(widest, ceil(width) + DocumentTextView.markerGap)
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
    #if os(macOS)
      view.needsDisplay = true
    #else
      let space = max(
        0, height(.paragraph, gap: false) - font(.paragraph, marks: []).lineHeight)
      view.textContainerInset = UIEdgeInsets(top: space / 2, left: 0, bottom: space / 2, right: 0)
      view.setNeedsDisplay()
    #endif
    view.invalidateIntrinsicContentSize()
    track()
  }

  /// The frames' sizes are for the default text size, and scale as the system scales the body
  /// style. iPhone and iPad draw the Mac's 15pt text at 17pt.
  private var scale: CGFloat {
    #if os(macOS)
      NSFont.preferredFont(forTextStyle: .body).pointSize / NSFont.systemFontSize
    #else
      UIFont.preferredFont(forTextStyle: .body).pointSize / 15
    #endif
  }

  private func height(_ kind: MessageBlock.Kind, gap: Bool) -> CGFloat {
    let line = scale * (gap ? host?.paragraphGap ?? 12 : lineHeight(kind))
    #if os(iOS)
      // iPhone's frame has a 22pt line and a 12pt gap at 17pt.
      if !regular, gap || lineHeight(kind) == 22 { return line * 15 / 17 }
    #endif
    return line
  }

  private func attributes(_ block: MessageBlock, gap: Bool, indent: CGFloat)
    -> [NSAttributedString.Key: Any]
  {
    let line = height(block.kind, gap: gap)
    let font = font(block.kind, marks: [])
    let style = NSMutableParagraphStyle()
    #if os(iOS)
      // TextKit 2 takes a baseline offset out of the line height. `render` centers the text instead.
      let fixed = gap
      if !gap { style.lineSpacing = max(0, line - font.lineHeight) }
      let offset: CGFloat = 0
    #else
      let fixed = true
      // The text system puts the space a line height adds above the text. The frames center the text.
      let offset = gap ? 0 : max(0, (line - font.ascender + font.descender) / 2)
    #endif
    if fixed {
      style.minimumLineHeight = line
      style.maximumLineHeight = line
    }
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
      .font: font, .foregroundColor: view.ink, .paragraphStyle: style,
      .baselineOffset: offset,
    ]
  }

  private func attributes(_ block: MessageBlock, _ span: MessageSpan) -> [NSAttributedString.Key:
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

  private func lineHeight(_ kind: MessageBlock.Kind) -> CGFloat {
    switch kind {
    case .heading1: 34
    case .heading2: 30
    case .heading3: 28
    default: 22
    }
  }

  private func font(_ kind: MessageBlock.Kind, marks: Set<MessageSpan.Mark>) -> PlatformFont {
    let (points, weight): (CGFloat, PlatformFont.Weight) =
      switch kind {
      case .heading1: (26, .bold)
      case .heading2: (22, .bold)
      case .heading3: (19, .semibold)
      default: (15, .regular)
      }
    let size = scale * points
    let bold = marks.contains(.bold) ? PlatformFont.Weight.bold : weight
    let font =
      kind == .code || marks.contains(.code)
      ? PlatformFont.monospacedSystemFont(ofSize: size, weight: bold)
      : PlatformFont.systemFont(ofSize: size, weight: bold)
    guard kind == .quote || marks.contains(.italic) else { return font }
    #if os(macOS)
      let italic = font.fontDescriptor.withSymbolicTraits(
        font.fontDescriptor.symbolicTraits.union(.italic))
      return NSFont(descriptor: italic, size: size) ?? font
    #else
      return font.fontDescriptor.withSymbolicTraits(
        font.fontDescriptor.symbolicTraits.union(.traitItalic)
      ).map { UIFont(descriptor: $0, size: size) } ?? font
    #endif
  }

  /// The text view's selection moved, or typing moved it.
  func selectionChanged() {
    // Ending a composition by a click removes its text and types it again in the same style.
    if replacement == nil { pending = nil }
    track()
    #if os(iOS)
      guard let menu = slash, let host, text.utf8.elementsEqual(host.document.text.utf8) else {
        return
      }
      let caret = menu.query.range.upperBound
      if selection != caret..<caret { slash = nil }
    #endif
  }

  /// Makes the body the first responder.
  public func focus() {
    #if os(macOS)
      view.window?.makeFirstResponder(view)
    #else
      view.becomeFirstResponder()
    #endif
  }

  /// The Undo stack that typing, formatting and `registerUndo` share.
  public var undoManager: UndoManager? { view.undoManager }
}

#if os(macOS)
  extension DocumentEditor {
    /// The body with its selected list items moved in or out a level, if they can move.
    func indented(by step: Int) -> [MessageBlock]? {
      guard let body = current, let selection, view.isEditable else { return nil }
      return body.indenting(by: step, in: selection)
    }

    func indent(by step: Int) {
      if let body = indented(by: step) { format(body) }
    }

    func handles(_ selector: Selector) -> Bool {
      if selector == #selector(NSResponder.deleteBackward), deletesMarker() { return true }
      // Tab moves list items too, and does nothing at the first or last level.
      let steps = [#selector(NSResponder.insertTab): 1, #selector(NSResponder.insertBacktab): -1]
      if let step = steps[selector], let body = current, let selection,
        !body.listItems(in: selection).isEmpty
      {
        indent(by: step)
        return true
      }
      return selector == #selector(NSResponder.cancelOperation) && host?.escape() == true
    }

    /// Selects a link's text, which the body then marks while the Link Editor has focus.
    public func show(_ link: MessageLink) {
      view.setSelectedRange(NSRange(link.range))
      view.scrollRangeToVisible(view.selectedRange())
    }

    /// The first line of the selection, in the view.
    public var selectedRect: CGRect {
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
  }
#else
  extension DocumentEditor {
    func changes(_ ranges: [NSValue], to text: String) -> Bool {
      typedSlash = text == "/" && ranges.count == 1
      if let menu = slash, view.markedTextRange == nil, text == "\n" || text == "\t" {
        selectSlash(menu, id: menu.choice)
        return false
      }
      guard ranges.count == 1, let range = ranges.first?.rangeValue else { return true }
      return changes(range, to: text)
    }

    func textDidChange() {
      typed()
      defer { typedSlash = false }
      guard typedSlash || slash != nil else { return }
      guard let host, let selection, let end = view.selectedTextRange?.end,
        view.isFirstResponder, view.undoManager?.isUndoing != true,
        view.undoManager?.isRedoing != true,
        text.utf8.elementsEqual(host.document.text.utf8),
        let query = SlashQuery(host.document, selection: selection),
        (typedSlash && query.text.isEmpty)
          || slash?.query.range.lowerBound == query.range.lowerBound,
        let offer = host.slashMenu(for: query)
      else { slash = nil; return }
      slash = SlashMenu(query, commands: offer.commands, caret: view.caretRect(for: end))
      if typedSlash && query.text.isEmpty {
        AccessibilityNotification.Announcement(offer.title).post()
      }
    }

    /// Selects a link's text, for the Link Editor.
    public func show(_ link: MessageLink) { view.selectedRange = NSRange(link.range) }

    /// Shows the Format panel in place of the keyboard, while the body keeps its selection.
    public func showFormat(_ shown: Bool) {
      guard formatting != shown else { return }
      if shown, !view.becomeFirstResponder() { return }
      formatting = shown
      view.inputView = shown ? UIView() : nil
      view.reloadInputViews()
    }

    /// The first line of the selection, in the view.
    public var selectedRect: CGRect {
      view.selectedTextRange.map(view.firstRect(for:)) ?? .zero
    }

    /// The window that shows the body.
    public var window: UIWindow? { view.window }

    func focusChanged(_ focused: Bool) {
      editing = focused
      guard !focused else { return }
      slash = nil
      showFormat(false)
    }
  }
#endif
