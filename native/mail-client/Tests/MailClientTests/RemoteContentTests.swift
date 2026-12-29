import Foundation
import MailContent
import MailDomain
import Testing
import WebKit

@testable import MailEngine
@testable import MailPresentation

@Test @MainActor func remoteContentKeepsTheChoiceSavedByTheExpoClient() throws {
  let name = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let key = "dev.unwired.remote-content-settings"
  #expect(RemoteContentSettings(defaults: defaults).policy == .ask)
  defaults.set("not settings", forKey: key)
  #expect(RemoteContentSettings(defaults: defaults).policy == .ask)

  defaults.set(#"{"policy":"never","overrides":{"work":"ask","home":"never"}}"#, forKey: key)
  let settings = RemoteContentSettings(defaults: defaults)
  #expect(settings.policy(for: "other") == .never && settings.policy(for: "work") == .ask)

  // Choosing for the device keeps each mailbox's own choice.
  settings.choose(.always)
  let reopened = RemoteContentSettings(defaults: defaults)
  #expect(reopened.policy(for: "other") == .always && reopened.policy(for: "home") == .never)
  // Never ends consent already given, even when Ask returns straight away.
  let before = settings.withdrawals
  settings.choose(.never)
  settings.choose(.ask)
  #expect(settings.withdrawals != before)
}

#if os(macOS)
  private actor Images: RemoteImages {
    private(set) var paths: [String] = []
    func image(_ url: URL) async throws(MailboxFailure) -> Data? {
      paths.append(url.path())
      return Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEElEQVR4nGP4z8AARAwQCgAf7gP9i18U1AAAAABJRU5ErkJggg=="
      )
    }
  }

  private final class RevealingView: WKWebView {
    var revealed: CGRect?
    override func scrollToVisible(_ rect: NSRect) -> Bool {
      revealed = rect
      return true
    }
  }

  private final class Loaded: NSObject, WKNavigationDelegate {
    let done = AsyncStream<Void>.makeStream()
    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
      done.continuation.yield()
    }
  }

  @Test(.hangLimit) @MainActor
  func imagesBesideTheScreenLoadOnceScrolledTo() async throws {
    let cells = (1...80).map { "<td>\($0)</td>" }.joined()
    let body = try await readerBody(
      html: """
        <p>Plan</p><img src='https://images.example/near' alt='Map'>
        <table><tr>\(cells)<td><img src='https://images.example/beside' alt='Tram'></td></tr></table>
        """, text: nil)
    let images = Images()
    let reader = MessageReader(body: body, sender: nil, transfer: { images }, validate: {})
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    let view = WKWebView(
      frame: CGRect(x: 0, y: 0, width: 340, height: 320), configuration: configuration)
    let window = NSWindow(
      contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.orderFrontRegardless()
    defer { window.close() }
    let host = RemoteImageHost()
    defer { host.stop() }
    host.attach(to: view)
    host.move(to: 0...320)
    let loaded = Loaded()
    view.navigationDelegate = loaded
    view.loadHTMLString(try #require(body.rich).document, baseURL: nil)
    var finished = loaded.done.stream.makeAsyncIterator()
    _ = await finished.next()
    host.update(RemoteImageAccess(reader: reader, policy: .always, consent: false, withdrawals: 0))
    await host.observe(label: "Image not loaded")
    try await waitUntil { await images.paths == ["/near"] }
    // Nothing may ask the other host yet, and no event marks that.
    try await Task.sleep(for: .milliseconds(200))
    #expect(await images.paths == ["/near"])
    // Tests never draw this window, so WebKit soon suspends the idle page, which holds back scroll
    // events. Waiting for the event here keeps the page running until the host has it. The time
    // limit cannot end this call, so the script gives up as `waitUntil` does.
    _ = try await view.callAsyncJavaScript(
      """
      const scrolled = new Promise((done, fail) => {
        addEventListener('scroll', done, { once: true });
        setTimeout(() => fail(new Error('No scroll event after 120 seconds')), 120_000);
      });
      scrollTo(document.documentElement.scrollWidth, 0);
      await scrolled;
      """, contentWorld: .defaultClient)
    try await waitUntil { await images.paths == ["/near", "/beside"] }
  }

  @Test(.hangLimit) @MainActor
  func aBlockedImagesDescriptionStaysApartFromTheTextAroundIt() async throws {
    let html = """
      <a href="https://shop.example/">Book<img src="https://images.example/a" alt="shop">.example</a>
      <a href="https://shop.example/">Book shop .example</a>
      """
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 320))
    // On the screen the description has a box of its own.
    view.mediaType = "print"
    let loaded = Loaded()
    view.navigationDelegate = loaded
    view.loadHTMLString(
      try #require(await readerBody(html: html, text: nil).rich).document, baseURL: nil)
    var finished = loaded.done.stream.makeAsyncIterator()
    _ = await finished.next()
    let widths = try await view.callAsyncJavaScript(
      "return [...document.querySelectorAll('a')].map((link) => Math.round(link.getBoundingClientRect().width))",
      contentWorld: .defaultClient)
    let both = try #require(widths as? [Int])
    #expect(both.count == 2 && both.first == both.last)
  }

  @Test(.hangLimit) @MainActor
  func theDocumentNeverHoldsALinksDestination() async throws {
    let rich = try #require(
      await readerBody(
        html: "<p title='Sender'><a href='https://shop.example/' title='Bank'>Shop</a></p>",
        text: nil
      ).rich)
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 340, height: 320))
    let links = MessageLinks()
    links.attach(to: view)
    defer { links.stop() }
    let loaded = Loaded()
    view.navigationDelegate = loaded
    view.loadHTMLString(rich.document, baseURL: nil)
    var finished = loaded.done.stream.makeAsyncIterator()
    _ = await finished.next()
    await links.offer(rich, naming: "Open Link")
    let page = try await view.callAsyncJavaScript(
      "return [document.querySelector('a').href, document.documentElement.outerHTML]",
      contentWorld: .defaultClient)
    let found = try #require(page as? [String])
    #expect(MessageLinks.index(in: URL(string: found[0])) == 0)
    #expect(!found[1].contains("shop.example") && !found[1].contains("title="))

    // Its help tag goes away with it.
    var pointed: Int? = 0
    links.pointed = { pointed = $0 }
    links.stop()
    #expect(pointed == nil)
  }

  @Test(.hangLimit) @MainActor
  func aFocusedLinkAsksTheReaderToShowIt() async throws {
    let rich = try #require(
      await readerBody(
        html: "<div style='height:300px'>Text</div><a href='https://shop.example/'>Shop</a>",
        text: nil
      ).rich)
    let view = RevealingView(frame: CGRect(x: 0, y: 0, width: 340, height: 640))
    let links = MessageLinks()
    links.attach(to: view)
    defer { links.stop() }
    let loaded = Loaded()
    view.navigationDelegate = loaded
    view.loadHTMLString(rich.document, baseURL: nil)
    var finished = loaded.done.stream.makeAsyncIterator()
    _ = await finished.next()
    await links.offer(rich, naming: "Open Link")
    // WebKit focuses nothing without an active window, so the page gets the event alone.
    let top = try await view.callAsyncJavaScript(
      """
      const link = document.querySelector('a');
      link.matches = () => true;
      link.dispatchEvent(new FocusEvent('focusin', { bubbles: true }));
      return link.getBoundingClientRect().top;
      """, contentWorld: .defaultClient)
    try await waitUntil { view.revealed != nil }
    let link = try #require(view.revealed).insetBy(dx: 0, dy: 24)
    #expect(try #require(top as? Double) >= 300 && link.minY == top as? Double)
  }

  @Test(.hangLimit) @MainActor
  func aLinkOfImagesWithoutADescriptionHasAName() async throws {
    let link = "<a href='https://shop.example/'>"
    let image = ReaderImage(
      source: "data:image/png;base64,AA==", width: 8, height: 8, bytes: 1)
    let rich = try #require(
      await readerBody(
        html: """
          \(link)<img src='cid:a'></a>\(link)<img src='cid:a'>&#8203;</a>
          \(link)<img src='cid:a' alt='Shop'></a>\(link)Shop</a>
          """,
        text: nil, inline: { _ in image }
      ).rich)
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 340, height: 320))
    let links = MessageLinks()
    links.attach(to: view)
    defer { links.stop() }
    let loaded = Loaded()
    view.navigationDelegate = loaded
    view.loadHTMLString(rich.document, baseURL: nil)
    var finished = loaded.done.stream.makeAsyncIterator()
    _ = await finished.next()
    await links.offer(rich, naming: "Open Link")
    let names = try await view.callAsyncJavaScript(
      "return [...document.querySelectorAll('a')].map((link) => link.ariaLabel ?? '')",
      contentWorld: .defaultClient)
    #expect(names as? [String] == ["Open Link", "Open Link", "", ""])
  }

  @Test(.hangLimit) @MainActor
  func aLinkThatIsNotOfferedLooksLikeText() async throws {
    // The second link is too deep for an underline of its own.
    let link = "<a href='https://shop.example/' style='text-decoration:none'>Shop</a>"
    let deep = String(repeating: "<div>", count: 509) + link
    let rich = try #require(await readerBody(html: link + deep, text: nil).rich)
    #expect(rich.document.contains("<span class=\"link-underline\">"))
    #expect(rich.document.contains("text-decoration-line: underline\""))
    let withheld = ReaderBody.Rich(
      document: rich.document, links: rich.linkRuns.map { ($0.runs, $0.href, [0]) },
      remoteImages: [], inlineImages: [:], text: rich.text, hasText: true)
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 340, height: 320))
    let links = MessageLinks()
    links.attach(to: view)
    defer { links.stop() }
    let loaded = Loaded()
    view.navigationDelegate = loaded
    view.loadHTMLString(withheld.document, baseURL: nil)
    var finished = loaded.done.stream.makeAsyncIterator()
    _ = await finished.next()
    await links.offer(withheld, naming: "Open Link")
    let underlined = try await view.callAsyncJavaScript(
      """
      return [...document.body.querySelectorAll('*')].filter((element) =>
        getComputedStyle(element).textDecorationLine.includes('underline')).length;
      """, contentWorld: .defaultClient)
    #expect(underlined as? Int == 0)
  }

  @Test(.hangLimit) @MainActor
  func aPlaceholderIsSmallWhenItsShareOfTheLineIs() async throws {
    let body = try await readerBody(
      html: """
        <div><img src="https://images.example/a" style="width:25%" height="80">
        <img src="https://images.example/b" style="width:50%" height="80"></div>
        <img src="https://images.example/c" width="1" height="80">
        <img src="https://images.example/d" width="1%" height="80">
        <div style="width:116px"><img src="https://images.example/e" width="10%" height="80">\
        <img src="https://images.example/f" width="90%" height="80"></div>
        <div style="width:32px"><img src="https://images.example/g" width="128" height="80"></div>
        <table><tr><td><img src="https://images.example/h" width="128" height="80"></td></tr></table>
        <table><tr><td><img src="https://images.example/i" style="width:100%"></td></tr></table>
        <div style="width:24px"><img src="https://images.example/j" style="height:64px"></div>
        <img src="https://images.example/k" height="80">
        """, text: nil)
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 340, height: 320))
    let host = RemoteImageHost()
    let layout = MessageLayout()
    defer {
      host.stop()
      layout.stop()
    }
    host.attach(to: view)
    layout.attach(to: view, in: nil)
    let loaded = Loaded()
    view.navigationDelegate = loaded
    view.loadHTMLString(try #require(body.rich).document, baseURL: nil)
    var finished = loaded.done.stream.makeAsyncIterator()
    _ = await finished.next()
    await host.observe(label: "Image not loaded")
    func small() async throws -> [Bool]? {
      // An idle page that nothing draws holds back its own resize events.
      try await view.callAsyncJavaScript(
        """
        dispatchEvent(new Event('resize'));
        return [...document.querySelectorAll('[data-remote]')]
          .map((slot) => slot.hasAttribute('data-small') && !slot.hasAttribute('data-large'));
        """, contentWorld: .defaultClient) as? [Bool]
    }
    #expect(
      try await small() == [true, false, true, true, true, true, true, false, false, true, false])
    let dividers = try await view.callAsyncJavaScript(
      "return [...document.querySelectorAll('[data-remote]')].slice(2, 4).map((slot) => slot.offsetWidth)",
      contentWorld: .defaultClient)
    #expect(dividers as? [Int] == [1, 3])
    // The first is 11.6 pixels wide, so padding would push the second below it.
    let line = try await view.callAsyncJavaScript(
      "return [...document.querySelectorAll('[data-remote]')].slice(4, 6).map((slot) => slot.offsetTop)",
      contentWorld: .defaultClient)
    let tops = try #require(line as? [Int])
    #expect(tops.count == 2 && tops.first == tops.last)
    try await layout.apply(scale: 1.5, fitWide: true)
    #expect(
      try await small() == [true, true, true, true, true, true, true, false, false, true, false])
    try await layout.apply(scale: 1, fitWide: true)
    #expect(
      try await small() == [true, false, true, true, true, true, true, false, false, true, false])
    view.frame.size.width = 200
    try await waitUntil {
      try await small() == [true, true, true, true, true, true, true, false, false, true, false]
    }
  }

  @Test(.hangLimit) @MainActor
  func aLoadedImageInheritsFromItsSendersBox() async throws {
    let body = try await readerBody(
      html: """
        <div style="width:200px;margin-top:40px">Title
        <img src="https://images.example/a" style="display:block;width:inherit;margin-top:inherit">
        </div>
        """, text: nil)
    let images = Images()
    let reader = MessageReader(body: body, sender: nil, transfer: { images }, validate: {})
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    let view = WKWebView(
      frame: CGRect(x: 0, y: 0, width: 340, height: 320), configuration: configuration)
    let host = RemoteImageHost()
    defer { host.stop() }
    host.attach(to: view)
    host.move(to: 0...320)
    let loaded = Loaded()
    view.navigationDelegate = loaded
    view.loadHTMLString(try #require(body.rich).document, baseURL: nil)
    var finished = loaded.done.stream.makeAsyncIterator()
    _ = await finished.next()
    host.update(RemoteImageAccess(reader: reader, policy: .always, consent: false, withdrawals: 0))
    await host.observe(label: "Image not loaded")
    var box: [String]?
    try await waitUntil {
      box =
        try await view.callAsyncJavaScript(
          """
          const image = document.querySelector('img');
          if (!image) return null;
          const { width, marginTop } = getComputedStyle(image);
          return [width, marginTop];
          """, contentWorld: .defaultClient) as? [String]
      return box != nil
    }
    #expect(box == ["200px", "40px"])
  }

  @Test(.hangLimit) @MainActor
  func authorizedImagesLoadOnlyNearTheVisibleText() async throws {
    let stops = (1...200).map { "<p>Lisbon stop \($0)</p>" }.joined()
    // Newsletters often leave images without a description.
    let body = try await readerBody(
      html: """
        <p>Plan</p><img src='https://images.example/near'>
        <img src='https://images.example/near' alt='Map' width='120' height='60'>\(stops)
        <p style='text-align:right;padding-right:20px'>
        <img src='https://images.example/far' alt='Tram' width='200'></p>
        """, text: nil)
    let images = Images()
    let reader = MessageReader(body: body, sender: nil, transfer: { images }, validate: {})
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    // The reader shows the document at its whole height and says which part is on the screen.
    let view = WKWebView(
      frame: CGRect(x: 0, y: 0, width: 340, height: 20_000), configuration: configuration)
    let window = NSWindow(
      contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.orderFrontRegardless()
    defer { window.close() }
    let host = RemoteImageHost()
    defer { host.stop() }
    host.attach(to: view)
    host.move(to: 0...320)
    let loaded = Loaded()
    view.navigationDelegate = loaded
    view.loadHTMLString(try #require(body.rich).document, baseURL: nil)
    var finished = loaded.done.stream.makeAsyncIterator()
    _ = await finished.next()
    func shown() async throws -> [String] {
      try await view.callAsyncJavaScript(
        """
        return [...document.querySelectorAll('[data-remote]')]
          .map((slot) => slot.localName === 'img' ? 'image' : slot.textContent);
        """, contentWorld: .defaultClient) as? [String] ?? []
    }

    host.update(RemoteImageAccess(reader: reader, policy: .ask, consent: false, withdrawals: 0))
    await host.observe(label: "Image not loaded")
    // Nothing may load without consent. No event marks that, here and in the two waits below.
    try await Task.sleep(for: .milliseconds(200))
    #expect(try await shown() == ["", "Map", "Tram"])
    #expect(await images.paths.isEmpty)

    // Settings withdrew this access before the window could update.
    host.update(
      RemoteImageAccess(
        reader: reader, policy: .ask, consent: true, withdrawals: 0, current: { false }))
    try await Task.sleep(for: .milliseconds(200))
    #expect(await images.paths.isEmpty)

    // Choosing the same policy again after Never is new access, though nothing else differs.
    host.update(RemoteImageAccess(reader: reader, policy: .ask, consent: true, withdrawals: 1))
    try await waitUntil { try await shown() == ["image", "image", "Tram"] }
    #expect(await host.displayed() == [0, 1])
    #expect(await images.paths == ["/near"])

    // The reader can have moved a quarter of a page since it last said so.
    let far = try #require(
      try await view.callAsyncJavaScript(
        "return document.querySelector('[data-remote=\"2\"]').getBoundingClientRect().top",
        contentWorld: .defaultClient) as? Double)
    host.move(to: (far - 600)...(far - 280))
    try await Task.sleep(for: .milliseconds(200))
    #expect(await images.paths == ["/near"])

    let end = try #require(
      try await view.callAsyncJavaScript(
        "return document.body.getBoundingClientRect().bottom", contentWorld: .defaultClient)
        as? Double)
    // A pinch shows another part of the document while the reader stays where it is.
    view.setMagnification(2, centeredAt: .zero)
    host.move(to: (end - 320)...end)
    try await Task.sleep(for: .milliseconds(200))
    #expect(await images.paths == ["/near"])
    view.setMagnification(1, centeredAt: .zero)
    try await waitUntil { try await shown() == ["image", "image", "image"] }
    #expect(await images.paths == ["/near", "/far"])

    // The declared size holds the space before, during and after loading.
    func width(_ selector: String) async throws -> Double? {
      try await view.callAsyncJavaScript(
        "return document.querySelector(selector)?.getBoundingClientRect().width",
        arguments: ["selector": selector], contentWorld: .defaultClient) as? Double
    }
    #expect(try await width("img[data-remote='1']") == 120)

    // Never restores every description. Asking again needs consent again.
    host.update(RemoteImageAccess(reader: reader, policy: .never, consent: false, withdrawals: 0))
    try await waitUntil { try await shown() == ["", "Map", "Tram"] }
    let held = try await view.callAsyncJavaScript(
      "return document.querySelector('[data-remote=\"1\"]').style.minHeight",
      contentWorld: .defaultClient)
    #expect(held as? String == "60px")
    host.update(RemoteImageAccess(reader: reader, policy: .ask, consent: false, withdrawals: 0))
    try await Task.sleep(for: .milliseconds(200))
    #expect(try await shown() == ["", "Map", "Tram"])
    #expect(await images.paths == ["/near", "/far"])

    // Inside an enlarged page, each box already leaves out how far that page has scrolled.
    func flag(_ script: String) async throws -> Bool {
      try await view.callAsyncJavaScript(script, contentWorld: .defaultClient) as? Bool == true
    }
    func scroll(to x: Double, _ y: Double) async throws {
      _ = try await view.callAsyncJavaScript(
        "scrollTo(x, y)", arguments: ["x": x, "y": y], contentWorld: .defaultClient)
    }
    view.setMagnification(2, centeredAt: .zero)
    try await waitUntil { try await flag("return visualViewport.scale === 2") }
    try await scroll(to: 0, end / 2)
    host.move(to: 0...320)
    try await waitUntil { try await flag("return visibleRange[0] === 0") }
    host.update(RemoteImageAccess(reader: reader, policy: .ask, consent: true, withdrawals: 0))
    try await Task.sleep(for: .milliseconds(200))
    #expect(try await shown() == ["", "Map", "Tram"])
    // Only the page scrolls here. The reader stays where it is.
    try await scroll(to: 170, end - 160)
    try await waitUntil { try await shown() == ["", "Map", "image"] }
    host.update(RemoteImageAccess(reader: reader, policy: .never, consent: false, withdrawals: 0))
    try await waitUntil { try await shown() == ["", "Map", "Tram"] }
    try await scroll(to: 0, 0)
    view.setMagnification(1, centeredAt: .zero)

    // An image still decoding when access ends never appears.
    _ = try await view.callAsyncJavaScript(
      """
      globalThis.decoding = new Promise((resolve) => { globalThis.finishDecoding = resolve; });
      HTMLImageElement.prototype.decode = () => { globalThis.started = true; return decoding; };
      """, contentWorld: .defaultClient)
    host.move(to: 0...320)
    host.update(RemoteImageAccess(reader: reader, policy: .ask, consent: true, withdrawals: 0))
    try await waitUntil { try await flag("return globalThis.started === true") }
    #expect(await host.displayed() == [])
    let before =
      try await view.callAsyncJavaScript(
        "return remoteWithdrawals", contentWorld: .defaultClient) as? Int
    host.update(RemoteImageAccess(reader: reader, policy: .never, consent: false, withdrawals: 0))
    try await waitUntil {
      try await view.callAsyncJavaScript(
        "return remoteWithdrawals", contentWorld: .defaultClient) as? Int != before
    }
    _ = try await flag("finishDecoding(); await decoding; await 0; return true")
    #expect(try await shown() == ["", "Map", "Tram"])
  }
#endif
