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

  private final class Loaded: NSObject, WKNavigationDelegate {
    let done = AsyncStream<Void>.makeStream()
    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
      done.continuation.yield()
    }
  }

  @Test(.timeLimit(.minutes(1))) @MainActor
  func authorizedImagesLoadOnlyNearTheVisibleText() async throws {
    let stops = (1...200).map { "<p>Lisbon stop \($0)</p>" }.joined()
    // Newsletters often leave images without a description.
    let body = readerBody(
      html: """
        <p>Plan</p><img src='https://images.example/near'>
        <img src='https://images.example/near' alt='Map' width='120' height='60'>\(stops)
        <img src='https://images.example/far' alt='Tram'>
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
    let loaded = Loaded()
    view.navigationDelegate = loaded
    view.loadHTMLString(try #require(body.rich).document, baseURL: nil)
    var finished = loaded.done.stream.makeAsyncIterator()
    _ = await finished.next()
    func shown() async throws -> [String] {
      try await view.callAsyncJavaScript(
        """
        return [...document.querySelectorAll('[data-remote]')]
          .map((slot) => slot.querySelector('img')?.complete ? 'image' : slot.textContent);
        """, contentWorld: .defaultClient) as? [String] ?? []
    }
    func wait(for expected: [String]) async throws {
      while try await shown() != expected { try await Task.sleep(for: .milliseconds(10)) }
    }

    host.update(RemoteImageAccess(reader: reader, policy: .ask, consent: false, withdrawals: 0))
    await host.observe(label: "Image not loaded")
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
    try await wait(for: ["image", "image", "Tram"])
    #expect(await images.paths == ["/near"])

    _ = try await view.callAsyncJavaScript(
      "window.scrollTo(0, document.documentElement.scrollHeight)", contentWorld: .defaultClient)
    try await wait(for: ["image", "image", "image"])
    #expect(await images.paths == ["/near", "/far"])

    // The declared size holds the space before, during and after loading.
    func width(_ selector: String) async throws -> Double? {
      try await view.callAsyncJavaScript(
        "return document.querySelector(selector)?.getBoundingClientRect().width",
        arguments: ["selector": selector], contentWorld: .defaultClient) as? Double
    }
    #expect(try await width("[data-remote='1'] img") == 120)

    // Never restores every description. Asking again needs consent again.
    host.update(RemoteImageAccess(reader: reader, policy: .never, consent: false, withdrawals: 0))
    try await wait(for: ["", "Map", "Tram"])
    let held = try await view.callAsyncJavaScript(
      "return document.querySelector('[data-remote=\"1\"]').style.minHeight",
      contentWorld: .defaultClient)
    #expect(held as? String == "60px")
    host.update(RemoteImageAccess(reader: reader, policy: .ask, consent: false, withdrawals: 0))
    try await Task.sleep(for: .milliseconds(200))
    #expect(try await shown() == ["", "Map", "Tram"])
    #expect(await images.paths == ["/near", "/far"])

    // An image still decoding when access ends never appears.
    _ = try await view.callAsyncJavaScript(
      """
      window.scrollTo(0, 0);
      globalThis.decoding = new Promise((resolve) => { globalThis.finishDecoding = resolve; });
      HTMLImageElement.prototype.decode = () => { globalThis.started = true; return decoding; };
      """, contentWorld: .defaultClient)
    host.update(RemoteImageAccess(reader: reader, policy: .ask, consent: true, withdrawals: 0))
    func flag(_ script: String) async throws -> Bool {
      try await view.callAsyncJavaScript(script, contentWorld: .defaultClient) as? Bool == true
    }
    while try await !flag("return globalThis.started === true") {
      try await Task.sleep(for: .milliseconds(10))
    }
    let before =
      try await view.callAsyncJavaScript(
        "return remoteWithdrawals", contentWorld: .defaultClient) as? Int
    host.update(RemoteImageAccess(reader: reader, policy: .never, consent: false, withdrawals: 0))
    while try await view.callAsyncJavaScript(
      "return remoteWithdrawals", contentWorld: .defaultClient) as? Int == before
    { try await Task.sleep(for: .milliseconds(10)) }
    _ = try await flag("finishDecoding(); await decoding; await 0; return true")
    #expect(try await shown() == ["", "Map", "Tram"])
  }
#endif
