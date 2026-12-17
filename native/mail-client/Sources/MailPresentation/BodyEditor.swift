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
    let view = UITextView()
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
      view.font = .systemFont(ofSize: 15)
      view.setAccessibilityLabel("Message body")
      view.string = model.draft.body.text
    #else
      view.allowsEditingTextAttributes = false
      view.dataDetectorTypes = []
      view.isScrollEnabled = false
      view.backgroundColor = .clear
      view.font = .preferredFont(forTextStyle: .body)
      view.adjustsFontForContentSizeCategory = true
      view.accessibilityLabel = "Message body"
      view.text = model.draft.body.text
    #endif
    view.isEditable = model.draft.body.supportsNativeEditing
    view.delegate = self
  }

  func mount() { mounted = true }
  func unmount() {
    mounted = false
    if model?.mobileOwner?.composer !== model { model?.tearDown() }
  }
  func lock(_ locked: Bool) {
    view.isEditable = !locked && model?.draft.body.supportsNativeEditing == true
  }

  func changed() {
    model?.assistance?.cancel()
    guard mounted, selectionEnd != nil, let model else { return }
    let undo = view.undoManager
    if undo?.isUndoing != true && undo?.isRedoing != true {
      let previous = model.draft.body
      model.edit { $0.body = try $0.body.editing(text) }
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
    func makeCoordinator() -> BodyEditor { editor }
    func makeNSView(context: Context) -> NSTextView {
      editor.mount()
      return editor.view
    }
    func updateNSView(_ view: NSTextView, context: Context) {}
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
  extension BodyEditor: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) { changed() }
  }

  struct NativeBody: UIViewRepresentable {
    let editor: BodyEditor
    func makeCoordinator() -> BodyEditor { editor }
    func makeUIView(context: Context) -> UITextView {
      editor.mount()
      return editor.view
    }
    func updateUIView(_ view: UITextView, context: Context) {}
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
