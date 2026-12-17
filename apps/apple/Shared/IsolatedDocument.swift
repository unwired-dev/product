#if PILOT_TESTING || os(macOS)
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

    // A Mac selection can take one fresh, fully loaded blank view. Never return a
    // used view to the spare slot, even when two windows open messages together.
    #if os(macOS)
      @AppStorage("UnwiredMessageZoom") private var zoom = 100
      var overrideZoom: Int? = nil
      private static var spare: (view: WKWebView, delegate: Coordinator)?
    #endif

    final class Coordinator: NSObject, WKNavigationDelegate {
      #if os(macOS)
        var ready = false

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
          if view === spare?.view {
            ready = true
          } else if spare == nil {
            let blank = makeBlankView()
            let delegate = Coordinator { spare = nil }
            spare = (blank, delegate)
            blank.navigationDelegate = delegate
            blank.loadHTMLString("", baseURL: nil)
          }
        }
      #endif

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

    private static func makeBlankView() -> WKWebView {
      let config = WKWebViewConfiguration()
      config.websiteDataStore = .nonPersistent()
      config.defaultWebpagePreferences.allowsContentJavaScript = false
      let view = WKWebView(frame: .zero, configuration: config)
      view.allowsLinkPreview = false
      return view
    }

    private func makeView(_ context: Context) -> WKWebView {
      let view: WKWebView
      #if os(macOS)
        if let spare = Self.spare, spare.delegate.ready {
          Self.spare = nil
          view = spare.view
        } else {
          view = Self.makeBlankView()
        }
      #else
        view = Self.makeBlankView()
      #endif
      view.navigationDelegate = context.coordinator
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
      func updateNSView(_ nsView: WKWebView, context: Context) {
        nsView.pageZoom = CGFloat(min(300, max(50, overrideZoom ?? zoom))) / 100
      }
      static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.navigationDelegate = nil
        view.stopLoading()
      }
    #endif
  }
#endif
