import MailDomain
import SwiftUI
import WebKit

struct Reader: View {
  let model: InboxModel
  let message: InboxMessage
  let compact, narrow: Bool
  @State private var fallback = false
  @Environment(\.colorScheme) private var scheme
  private var colors: MailColors { MailColors(scheme: scheme) }
  #if os(iOS)
    private var topInset: CGFloat { compact ? 8 : 28 }
    private var inset: CGFloat { compact ? 24 : narrow ? 23 : 46 }
    @ScaledMetric private var subjectSize: CGFloat = 23
    private var metadataSpacing: CGFloat { compact ? 2 : 4 }
    private let bodyInset: CGFloat = 19
    private var caption: Font { .footnote }
    private var sender: Font { compact ? .body : .subheadline }
  #else
    private let topInset: CGFloat = 21
    private let inset: CGFloat = 40
    private let subjectSize: CGFloat = 20
    private let metadataSpacing: CGFloat = 2
    private let bodyInset: CGFloat = 16
    private var caption: Font { .subheadline }
    private var sender: Font { .body }
  #endif

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(message.subject)
        .font(compact ? .headline : .system(size: subjectSize, weight: .bold))
        .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
        .accessibilityAddTraits(.isHeader)
      if compact {
        Text("1 Message").font(.subheadline).foregroundStyle(colors.secondary)
          .padding(.top, 28).padding(.bottom, 30)
      }
      HStack(alignment: compact ? .center : .top, spacing: 10) {
        if compact {
          Text(message.sender.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined())
            .font(.caption.weight(.semibold)).foregroundStyle(colors.secondary)
            .frame(width: 36, height: 36)
            .background(colors.avatar, in: Circle())
            .overlay(Circle().strokeBorder(colors.avatarEdge))
            .accessibilityHidden(true)
        }
        VStack(alignment: .leading, spacing: metadataSpacing) {
          HStack {
            Text(message.sender).fontWeight(.semibold)
            if !compact { Text(message.address).foregroundStyle(colors.secondary) }
          }
          .frame(minHeight: compact ? 22 : nil)
          if let recipients = message.recipients {
            Text((compact ? "to " : "To: ") + recipients.joined(separator: ", "))
              .font(caption).foregroundStyle(colors.secondary)
              .frame(minHeight: compact ? 18 : nil)
          }
        }
        Spacer()
        Text(message.time).font(caption).foregroundStyle(colors.secondary)
      }
      .font(sender)
      #if os(iOS)
        .padding(.top, compact ? 0 : 20)
        .padding(.bottom, compact ? 10 : 16)
      #else
        .padding(.top, 16).padding(.bottom, 13)
      #endif
      if !compact {
        colors.rule.frame(height: 1)
          .padding(.bottom, bodyInset)
      }
      if let body = model.body {
        if let rich = body.rich, !fallback {
          IsolatedDocument(document: rich.document, fallback: $fallback)
        } else {
          ScrollView {
            Text(body.plainText).frame(maxWidth: .infinity, alignment: .leading).textSelection(
              .enabled)
          }
        }
      } else if model.readerFailed {
        Button("Try Again") { model.select(message.id) }
      } else {
        ProgressView()
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, inset)
    .padding(.top, topInset)
    .foregroundStyle(colors.primary)
    .background(colors.content.ignoresSafeArea())
    .toolbar {
      #if os(iOS)
        if compact {
          ToolbarItem(placement: .topBarLeading) {
            Text(model.unread.formatted()).font(.subheadline.weight(.semibold))
              .foregroundStyle(colors.content).frame(minWidth: 22, minHeight: 22)
              .background(colors.primary, in: Capsule())
              .accessibilityLabel("\(model.unread) unread")
          }
        }
        ToolbarItem(placement: compact ? .bottomBar : .topBarLeading) { archive }
      #else
        ToolbarItem { archive }
      #endif
    }
  }

  private var archive: some View {
    Button("Archive", systemImage: "archivebox") { model.archive() }
      .keyboardShortcut("e", modifiers: [])
      .disabled(!model.canArchive)
  }
}

#if os(iOS)
  private typealias PlatformView = UIViewRepresentable
#else
  private typealias PlatformView = NSViewRepresentable
#endif

// Each selection gets a fresh web view. The only navigation is our own local document.
private struct IsolatedDocument: PlatformView {
  let document: String
  @Binding var fallback: Bool

  final class Coordinator: NSObject, WKNavigationDelegate {
    let fail: () -> Void
    init(fail: @escaping () -> Void) { self.fail = fail }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async
      -> WKNavigationActionPolicy
    {
      action.navigationType == .other && action.targetFrame?.isMainFrame == true
        && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
    }

    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
      fail()
    }

    func webView(
      _ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
      withError error: any Error
    ) {
      fail()
    }

    func webViewWebContentProcessDidTerminate(_ view: WKWebView) { fail() }
  }

  func makeCoordinator() -> Coordinator { Coordinator { fallback = true } }

  private func makeView(_ context: Context) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.defaultWebpagePreferences.allowsContentJavaScript = false
    let view = WKWebView(frame: .zero, configuration: config)
    view.navigationDelegate = context.coordinator
    view.allowsLinkPreview = false
    view.loadHTMLString(document, baseURL: nil)
    return view
  }

  #if os(iOS)
    func makeUIView(context: Context) -> WKWebView { makeView(context) }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
      view.navigationDelegate = nil
      view.stopLoading()
    }
  #else
    func makeNSView(context: Context) -> WKWebView { makeView(context) }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
      view.navigationDelegate = nil
      view.stopLoading()
    }
  #endif
}
