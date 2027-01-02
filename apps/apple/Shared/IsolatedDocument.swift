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
    @Environment(\.receivedMessageScale) private var scale
    @Environment(\.linkChoice) private var linkChoice
    @Environment(\.dateMarks) private var dateMarks
    @Environment(\.openURL) private var openURL
    @Environment(\.remoteImageAccess) private var remoteImages
    @Environment(\.remoteImageLabel) private var imageLabel
    @Environment(\.openLinkLabel) private var openLabel
    #if os(iOS)
      @Environment(\.copyLinkLabel) private var copyLabel
    #endif

    // A Mac message can take one fresh, fully loaded blank view. Never return a
    // used view to the spare slot, even when two messages open together.
    #if os(macOS)
      private static var spare: (view: WKWebView, delegate: Coordinator)?
    #endif

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
      let images = RemoteImageHost()
      var label = ""
      #if os(macOS)
        var ready = false
      #endif
      let links = MessageLinks()
      let dates = DocumentDates()
      var rich: ReaderBody.Rich?
      weak var linkChoice: LinkChoice?
      var openURL: OpenURLAction?
      var openLabel = ""
      #if os(iOS)
        var copyLabel = ""
      #endif
      private var loaded = false
      private var scale: CGFloat = 1
      private var fitWide = true
      private let layout = MessageLayout()
      private var measuring: Task<Void, Never>?

      func attach(to view: WKWebView, in viewport: DocumentViewport?) {
        layout.attach(to: view, in: viewport)
        links.attach(to: view)
        dates.attach(to: view)
        links.pointed = { [weak self] link in
          if let self, let rich { linkChoice?.point(at: link, in: rich) }
        }
        images.attach(to: view)
        if let viewport { images.move(to: viewport.visible) }
        viewport?.moved = { [weak images] in images?.move(to: $0) }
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
        if let rich {
          Task {
            await links.offer(rich, naming: openLabel)
            dates.load()
          }
        }
        Task { await images.observe(label: label) }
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
        links.stop()
        dates.stop()
        images.stop()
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
        if let link = MessageLinks.index(in: action.request.url), let rich {
          choose(link, in: rich)
        }
        return action.navigationType == .other && action.targetFrame?.isMainFrame == true
          && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
      }

      private func choose(_ link: Int, in rich: ReaderBody.Rich) {
        if let openURL {
          linkChoice?.choose(link, in: rich, displaying: images, with: openURL)
        }
      }

      #if os(iOS)
        // The menu names the whole destination, so a person can see it before they open it.
        func webView(
          _ view: WKWebView, contextMenuConfigurationFor element: WKContextMenuElementInfo
        ) async -> UIContextMenuConfiguration? {
          guard let link = MessageLinks.index(in: element.linkURL), let rich,
            let destination = await linkChoice?.inspect(link, in: rich)?.destination
          else { return nil }
          return UIContextMenuConfiguration(actionProvider: { [weak self, openLabel, copyLabel] _ in
            UIMenu(
              title: destination,
              children: [
                UIAction(title: openLabel) { _ in self?.choose(link, in: rich) },
                UIAction(title: copyLabel) { _ in self?.linkChoice?.copy(link, in: rich) },
              ])
          })
        }
      #endif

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
      #else
        config.preferences.tabFocusesLinks = true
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
      // iPhone and iPad show the link menu only with previews, which the menu leaves out.
      #if os(macOS)
        view.allowsLinkPreview = false
      #endif
      #if os(iOS)
        // An opaque view is black in Dark until WebKit first draws. Show the reader behind it.
        view.isOpaque = false
      #endif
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
      view.uiDelegate = context.coordinator
      context.coordinator.attach(to: view, in: viewport)
      context.coordinator.rich = rich
      context.coordinator.linkChoice = linkChoice
      context.coordinator.openURL = openURL
      view.loadHTMLString(rich.document, baseURL: nil)
      return view
    }

    private func update(_ view: WKWebView, _ context: Context) {
      // The links of the same document can lead elsewhere after another read.
      context.coordinator.rich = rich
      context.coordinator.update(view, scale: scale, fitWide: fitWide)
      context.coordinator.dates.marks = dateMarks
      context.coordinator.label = imageLabel
      context.coordinator.openLabel = openLabel
      context.coordinator.images.update(remoteImages)
    }

    #if os(iOS)
      func makeUIView(context: Context) -> WKWebView { makeView(context) }
      func updateUIView(_ uiView: WKWebView, context: Context) {
        update(uiView, context)
        context.coordinator.copyLabel = copyLabel
      }
      static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        view.navigationDelegate = nil
        view.stopLoading()
      }
    #else
      func makeNSView(context: Context) -> WKWebView { makeView(context) }
      func updateNSView(_ nsView: WKWebView, context: Context) { update(nsView, context) }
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

      // A link's address means something only to the app, so WebKit can only offer to open it.
      override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        for item in menu.items
        where [
          "WKMenuItemIdentifierOpenLinkInNewWindow", "WKMenuItemIdentifierDownloadLinkedFile",
          "WKMenuItemIdentifierCopyLink",
        ].contains(item.identifier?.rawValue) {
          menu.removeItem(item)
        }
      }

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
