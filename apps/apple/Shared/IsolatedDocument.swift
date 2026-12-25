#if PILOT_TESTING || os(macOS) || (os(iOS) && REGISTRATION)
  import MailDomain
  import MailPresentation
  import SwiftUI
  import WebKit

  #if os(iOS)
    typealias PlatformView = UIViewRepresentable
  #else
    typealias PlatformView = NSViewRepresentable
  #endif

  // Each message near the screen gets a fresh web view. The only navigation is our own local
  // document. The reader's scroll view shows the document at its whole height.
  struct IsolatedDocument: PlatformView {
    let rich: ReaderBody.Rich
    @Binding var fallback: Bool
    @AppStorage("UnwiredFitWideMessages") private var fitWide = true
    @Environment(\.documentViewport) private var viewport
    #if os(iOS)
      @Environment(\.receivedMessageScale) private var scale
      @Environment(\.remoteImageAccess) private var remoteImages
      @Environment(\.remoteImageLabel) private var imageLabel
    #endif

    // A Mac message can take one fresh, fully loaded blank view. Never return a
    // used view to the spare slot, even when two messages open together.
    #if os(macOS)
      @AppStorage("UnwiredMessageZoom") private var zoom = 100
      var overrideZoom: Int?
      private static var spare: (view: WKWebView, delegate: Coordinator)?
    #endif

    final class Coordinator: NSObject, WKNavigationDelegate {
      #if os(iOS)
        let images = RemoteImageHost()
        var label = ""
      #else
        var ready = false
      #endif
      private var loaded = false
      private var scale: CGFloat = 1
      private var fitWide = true
      private let layout = MessageLayout()
      private var measuring: Task<Void, Never>?

      func attach(to view: WKWebView, in viewport: DocumentViewport?) {
        layout.attach(to: view, in: viewport)
        #if os(iOS)
          images.attach(to: view)
          if let viewport { images.move(to: viewport.visible) }
          viewport?.moved = { [weak images] in images?.move(to: $0) }
        #endif
      }

      func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        #if os(macOS)
          if view === spare?.view {
            ready = true
            return
          }
          if spare == nil {
            let blank = makeBlankView()
            let delegate = Coordinator { spare = nil }
            spare = (blank, delegate)
            blank.navigationDelegate = delegate
            blank.loadHTMLString("", baseURL: nil)
          }
        #endif
        loaded = true
        measure(view)
        #if os(iOS)
          Task { await images.observe(label: label) }
        #endif
      }

      func update(_ view: WKWebView, scale: CGFloat, fitWide: Bool) {
        guard self.scale != scale || self.fitWide != fitWide else { return }
        self.scale = scale
        self.fitWide = fitWide
        if loaded { measure(view) }
      }

      func stop() {
        measuring?.cancel()
        layout.stop()
        #if os(iOS)
          images.stop()
        #endif
      }

      private func measure(_ view: WKWebView) {
        measuring?.cancel()
        measuring = Task { [layout, scale, fitWide, fail] in
          guard !Task.isCancelled else { return }
          do {
            try await layout.apply(scale: scale, fitWide: fitWide)
          } catch {
            if !Task.isCancelled { fail() }
          }
        }
      }

      let fail: () -> Void
      init(fail: @escaping () -> Void) { self.fail = fail }

      func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async
        -> WKNavigationActionPolicy
      {
        action.navigationType == .other && action.targetFrame?.isMainFrame == true
          && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
      }

      func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: any Error)
      {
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
      #if os(iOS)
        config.defaultWebpagePreferences.preferredContentMode = .mobile
      #endif
      #if os(iOS)
        let view = WKWebView(frame: .zero, configuration: config)
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.scrollView.bouncesVertically = false
        view.scrollView.showsVerticalScrollIndicator = false
        view.scrollView.scrollsToTop = false
      #else
        let view = DocumentView(frame: .zero, configuration: config)
      #endif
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
      context.coordinator.attach(to: view, in: viewport)
      view.loadHTMLString(rich.document, baseURL: nil)
      return view
    }

    #if os(iOS)
      func makeUIView(context: Context) -> WKWebView { makeView(context) }
      func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.update(uiView, scale: scale, fitWide: fitWide)
        context.coordinator.label = imageLabel
        context.coordinator.images.update(remoteImages)
      }
      static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        view.navigationDelegate = nil
        view.stopLoading()
      }
    #else
      func makeNSView(context: Context) -> WKWebView { makeView(context) }
      func updateNSView(_ nsView: WKWebView, context: Context) {
        let scale = CGFloat(min(300, max(50, overrideZoom ?? zoom))) / 100
        context.coordinator.update(nsView, scale: scale, fitWide: fitWide)
      }
      static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        view.navigationDelegate = nil
        view.stopLoading()
      }
    #endif
  }

  #if os(macOS)
    /// Scrolls sideways only. The reader around it scrolls up and down.
    private final class DocumentView: WKWebView {
      private var sideways = false

      override func scrollWheel(with event: NSEvent) {
        if event.phase == .began || event.phase.isEmpty && event.momentumPhase.isEmpty {
          sideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        }
        if sideways {
          super.scrollWheel(with: event)
        } else {
          nextResponder?.scrollWheel(with: event)
        }
      }
    }
  #endif
#endif
