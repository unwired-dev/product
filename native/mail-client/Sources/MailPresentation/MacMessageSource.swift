#if os(macOS)
  import MailDomain
  import MailEngine
  import SwiftUI
  import UniformTypeIdentifiers

  /// One message's Raw Message Source, read from its provider when its window opens and kept only
  /// in memory.
  @Observable public final class MacMessageSource {
    enum Phase: Equatable { case loading, loaded(Data, text: String), unavailable }

    public let id: MailboxProjection.ID
    let subject: String
    let catalog: InterfaceCatalog
    private let message: InboxMessage
    private let worker: MailboxWorker
    private(set) var phase = Phase.loading

    init(
      id: MailboxProjection.ID, message: InboxMessage, worker: MailboxWorker,
      catalog: InterfaceCatalog
    ) {
      self.id = id
      self.message = message
      self.worker = worker
      self.catalog = catalog
      subject = message.subject
    }

    var failure: String {
      worker.provider == "imap"
        ? catalog.text("reading.original.unavailable_imap")
        : catalog.text(
          "reading.original.unavailable",
          values: ["provider": catalog.text("mailProviders." + worker.provider)])
    }

    /// Yields when this device loses the account, when the window must close.
    public func revocations() -> AsyncStream<Void> { worker.revocations() }

    func load() async {
      phase = .loading
      do {
        let bytes = try await worker.source(of: message)
        let text = await Self.text(bytes)
        try Task.checkCancellation()
        phase = .loaded(bytes, text: text)
      } catch {
        if !Task.isCancelled { phase = .unavailable }
      }
    }

    // Latin-1 has a character for every byte, so mail in another encoding still shows whole.
    @concurrent private nonisolated static func text(_ bytes: Data) async -> String {
      String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1) ?? ""
    }

    /// Copies the shown text, and the unchanged bytes for apps that take a message.
    func copy(to pasteboard: NSPasteboard = .general) {
      guard case .loaded(let bytes, let text) = phase else { return }
      pasteboard.clearContents()
      pasteboard.setString(text, forType: .string)
      pasteboard.setData(bytes, forType: .init(UTType.emailMessage.identifier))
    }
  }

  public struct MacSourceView: View {
    private let source: MacMessageSource
    @State private var attempt = 0
    @State private var copies = 0
    @State private var copied = false
    @Environment(\.colorScheme) private var scheme
    private var colors: MailColors { MailColors(scheme: scheme) }

    public init(source: MacMessageSource) { self.source = source }

    private func label(_ name: String) -> String { source.catalog.text("reading.original." + name) }

    private var loaded: String? {
      if case .loaded(_, let text) = source.phase { return text }
      return nil
    }

    public var body: some View {
      VStack(spacing: 0) {
        titleBar
        colors.separator.frame(height: 1)
        switch source.phase {
        case .loading: loading
        case .loaded(_, let text): SourceText(text: text, label: label("title"))
        case .unavailable: unavailable
        }
      }
      .font(.body).foregroundStyle(colors.primary)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .overlay(alignment: .bottom) { if copied { toast } }
      .animation(.easeOut(duration: 0.2), value: copied)
      .background(colors.content)
      .ignoresSafeArea()
      .windowButtons(at: CGPoint(x: 21, y: 19.5))
      .task(id: attempt) { await source.load() }
      .task(id: copies) {
        guard copies > 0 else { return }
        copied = true
        AccessibilityNotification.Announcement(label("copied")).post()
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
        copied = false
      }
    }

    private var titleBar: some View {
      HStack(spacing: MailSpacing.m) {
        VStack(alignment: .leading, spacing: 0) {
          Text(label("title")).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
            .frame(height: 16)
          Text(source.subject).font(.subheadline).foregroundStyle(colors.secondary)
            .frame(height: 14)
        }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        Button(label("copy")) {
          source.copy()
          copies += 1
        }.buttonStyle(SourceButtonStyle()).disabled(loaded == nil)
      }
      // The window controls sit in the leading space.
      .padding(.leading, 101).padding(.trailing, 15).padding(.top, 1).frame(height: 52)
    }

    private var loading: some View {
      VStack(alignment: .leading, spacing: MailSpacing.m) {
        HStack(spacing: MailSpacing.s) {
          ProgressView().controlSize(.small).frame(width: 16, height: 16).accessibilityHidden(true)
          Text(label("downloading")).foregroundStyle(colors.secondary)
        }
        ForEach([694, 560, 630, 380], id: \.self) { width in
          colors.quiet.frame(maxWidth: width, maxHeight: 10)
            .clipShape(.rect(cornerRadius: MailRadius.control))
        }.accessibilityHidden(true)
      }
      .padding(.horizontal, 33).padding(.top, 20)
      .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var unavailable: some View {
      VStack(alignment: .leading, spacing: MailSpacing.m) {
        Text(source.failure).fixedSize(horizontal: false, vertical: true)
        Button(source.catalog.text("common.retry")) { attempt += 1 }
          .buttonStyle(SourceButtonStyle())
      }
      .padding(MailSpacing.m).frame(maxWidth: .infinity, alignment: .leading)
      .background(colors.quiet, in: .rect(cornerRadius: 10))
      .padding(.horizontal, 33).padding(.top, 20)
      .onAppear { AccessibilityNotification.Announcement(source.failure).post() }
    }

    private var toast: some View {
      Label(label("copied"), systemImage: "doc.on.doc")
        .labelReservedIconWidth(22).labelIconToTitleSpacing(10).font(.title3.weight(.semibold))
        .foregroundStyle(colors.primary)
        .padding(.leading, MailSpacing.l).padding(.trailing, MailSpacing.xl).frame(height: 48)
        .glassEffect().padding(.bottom, MailSpacing.l)
        .transition(.opacity)
    }
  }

  private struct SourceButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
      let colors = MailColors(scheme: scheme)
      configuration.label.foregroundStyle(enabled ? colors.primary : colors.disabledText)
        .padding(.horizontal, MailSpacing.m).frame(height: 28)
        .background(
          enabled ? colors.quiet : colors.disabledFill, in: .rect(cornerRadius: MailRadius.control)
        )
        .opacity(configuration.isPressed ? 0.8 : 1).contentShape(Rectangle()).fixedSize()
    }
  }

  /// Plain text only: nothing in it is rendered, detected or loaded. TextKit lays out just the
  /// paragraphs in view, so a source of many megabytes still scrolls.
  private struct SourceText: NSViewRepresentable {
    let text, label: String

    func makeNSView(context: Context) -> NSScrollView {
      let scroll = SourceTextView.scrollableTextView()
      scroll.drawsBackground = false
      // The view already starts below the title bar.
      scroll.automaticallyAdjustsContentInsets = false
      guard let view = scroll.documentView as? NSTextView else { return scroll }
      view.isEditable = false
      view.isRichText = false
      view.drawsBackground = false
      view.textContainerInset = NSSize(width: 33, height: 20)
      view.textContainer?.lineFragmentPadding = 0
      // The frames' 12/18 is for the default text size, and scales as macOS scales the body style.
      let scale = NSFont.preferredFont(forTextStyle: .body).pointSize / NSFont.systemFontSize
      let style = NSMutableParagraphStyle()
      style.minimumLineHeight = 18 * scale
      style.maximumLineHeight = 18 * scale
      view.defaultParagraphStyle = style
      view.typingAttributes = [
        .font: NSFont.monospacedSystemFont(ofSize: 12 * scale, weight: .regular),
        .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
      ]
      view.string = text
      view.setAccessibilityLabel(label)
      return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}
  }

  /// TextKit's first layout does not draw a last line that shows only in part, so a second follows.
  private final class SourceTextView: NSTextView {
    private var laidOut = false

    override func layout() {
      super.layout()
      guard !laidOut else { return }
      laidOut = true
      Task { needsLayout = true }
    }
  }
#endif
