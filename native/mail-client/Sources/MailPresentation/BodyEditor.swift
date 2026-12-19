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
    let view = NSTextView()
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
      view.font = Self.font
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
      // AppKit has no Dynamic Type notification of its own; text size changes post this one.
      NSWorkspace.shared.notificationCenter.addObserver(
        self, selector: #selector(textSizeChanged),
        name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    #endif
  }

  #if os(macOS)
    /// The frames' 15pt Mac body at the default text size, scaled as macOS scales the body style.
    private static var font: NSFont {
      .systemFont(
        ofSize: 15 * NSFont.preferredFont(forTextStyle: .body).pointSize / NSFont.systemFontSize)
    }

    // Also posted for Reduce Motion, Increase Contrast and Reduce Transparency.
    @objc private func textSizeChanged() {
      let font = Self.font
      guard view.font != font else { return }
      view.font = font
      view.invalidateIntrinsicContentSize()
    }
  #endif

  func mount() { mounted = true }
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
      model.edit { $0.body = try $0.body.editing(text, replacing: range) }
      if model.draft.body != previous { undoBody(previous) }
    }
    view.invalidateIntrinsicContentSize()
  }

  // The text system reverses the characters. Pair it with the original semantic runs.
  private func undoBody(_ previous: [Draft.Block]) {
    view.undoManager?.registerUndo(withTarget: self) { editor in
      guard let model = editor.model, editor.mounted else { return }
      editor.undoBody(model.draft.body)
      model.edit { $0.body = previous }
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
    #else
      view.text = model.draft.body.text
      view.selectedRange = range
    #endif
    view.invalidateIntrinsicContentSize()
  }
}

#if os(macOS)
  extension BodyEditor: NSTextViewDelegate {
    func textDidChange(_ notification: Notification) { changed() }
  }

  struct NativeBody: NSViewRepresentable {
    let editor: BodyEditor
    let label: String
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
      return CGSize(width: width, height: max(100, layout.usedRect(for: container).height + 24))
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
      let index = menu.highlight ?? 0
      switch command.input {
      case "\t", "\r": model.selectSlash(menu, index: index)
      case UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow:
        let step = command.input == UIKeyCommand.inputUpArrow ? -1 : 1
        let next = min(menu.rows.count - 1, max(0, index + step))
        model.slash?.highlight = next
        if let catalog = model.mobileOwner?.catalog {
          AccessibilityNotification.Announcement(menu.rows[next].announcement(catalog)).post()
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
        model.selectSlash(menu, index: menu.highlight ?? 0)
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
      model.slash = SlashMenu(query, catalog: catalog, caret: textView.caretRect(for: end))
      if typedSlash && query.text.isEmpty {
        AccessibilityNotification.Announcement(catalog.text("drafts.slashMenu.title")).post()
      }
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
      guard let model, let menu = model.slash,
        text.utf8.elementsEqual(model.draft.body.text.utf8)
      else { return }
      let caret = menu.query.range.upperBound
      if selection != caret..<caret { model.slash = nil }
    }

    func textViewDidEndEditing(_ textView: UITextView) { model?.slash = nil }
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
