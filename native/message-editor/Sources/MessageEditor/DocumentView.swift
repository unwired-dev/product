import SwiftUI

/// Shows a `DocumentEditor`, which one view can use at a time.
public struct DocumentView: View {
  private let editor: DocumentEditor
  private let label: String
  private let regular: Bool
  private let minHeight: CGFloat

  /// `minHeight` is the visible part of the page, so that a click or tap below the text also
  /// places the caret. `regular` is the iPad's line height, which the Mac does not use.
  public init(editor: DocumentEditor, label: String, regular: Bool = true, minHeight: CGFloat) {
    self.editor = editor
    self.label = label
    self.regular = regular
    self.minHeight = minHeight
  }

  public var body: some View {
    #if os(macOS)
      TextViewHost(editor: editor, label: label, minHeight: minHeight)
    #else
      TextViewHost(editor: editor, label: label, regular: regular, minHeight: minHeight)
    #endif
  }
}

#if os(macOS)
  private struct TextViewHost: NSViewRepresentable {
    let editor: DocumentEditor
    let label: String
    let minHeight: CGFloat
    func makeCoordinator() -> DocumentEditor { editor }
    func makeNSView(context: Context) -> NSTextView {
      editor.mount()
      return editor.view
    }
    func updateNSView(_ view: NSTextView, context: Context) { view.setAccessibilityLabel(label) }
    static func dismantleNSView(_ view: NSTextView, coordinator: DocumentEditor) {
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
  private struct TextViewHost: UIViewRepresentable {
    let editor: DocumentEditor
    let label: String
    let regular: Bool
    let minHeight: CGFloat
    func makeCoordinator() -> DocumentEditor { editor }
    func makeUIView(context: Context) -> UITextView {
      editor.mount()
      return editor.view
    }
    func updateUIView(_ view: UITextView, context: Context) {
      view.accessibilityLabel = label
      editor.regular = regular
    }
    static func dismantleUIView(_ view: UITextView, coordinator: DocumentEditor) {
      coordinator.unmount()
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize?
    {
      guard let width = proposal.width else { return nil }
      let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      return CGSize(width: width, height: max(minHeight, size.height))
    }
  }
#endif
