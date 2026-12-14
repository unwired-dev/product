#if PILOT_TESTING
  import MailDomain
  import SwiftUI
  import WebKit

  #if os(iOS)
    typealias PlatformView = UIViewRepresentable
  #else
    typealias PlatformView = NSViewRepresentable
  #endif

  // Each selection gets a fresh web view. The only navigation is our own local document.
  struct IsolatedDocument: PlatformView {
    let rich: ReaderBody.Rich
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
      view.loadHTMLString(rich.document, baseURL: nil)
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
#endif
