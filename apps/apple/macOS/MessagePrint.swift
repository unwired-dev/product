import AppKit
import WebKit

/// The print renderer has no navigation, script, credentials or persistent website data.
final class MessagePrint: NSObject, WKNavigationDelegate {
  private weak var window: NSWindow?
  private var view: WKWebView?
  private var valid: () -> Bool = { false }
  private var finish: (() -> Void)?
  private var timeout: Task<Void, Never>?

  func start(
    _ html: String, window: NSWindow, valid: @escaping () -> Bool, finish: @escaping () -> Void
  ) {
    self.window = window
    self.valid = valid
    self.finish = finish
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.defaultWebpagePreferences.allowsContentJavaScript = false
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 720, height: 900), configuration: config)
    self.view = view
    view.navigationDelegate = self
    view.loadHTMLString(html, baseURL: nil)
    timeout = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(20)) } catch { return }
      self?.fail()
    }
  }

  func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async
    -> WKNavigationActionPolicy
  {
    action.navigationType == .other && action.targetFrame?.isMainFrame == true
      && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
  }

  func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
    guard valid(), let window, window.attachedSheet == nil else { cancel(); return }
    timeout?.cancel()
    let info = NSPrintInfo()
    info.isHorizontallyCentered = false
    info.isVerticallyCentered = false
    info.horizontalPagination = .fit
    let operation = view.printOperation(with: info)
    // WebKit's printing view starts with a zero frame, which the print panel can trap on.
    operation.view?.frame = view.bounds
    operation.runModal(
      for: window, delegate: self, didRun: #selector(done(_:success:context:)), contextInfo: nil)
  }

  @objc private func done(
    _ operation: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?
  ) {
    cancel()
  }

  func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
    fail()
  }
  func webView(
    _ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: any Error
  ) { fail() }
  func webViewWebContentProcessDidTerminate(_ view: WKWebView) { fail() }

  private func fail() {
    defer { cancel() }
    guard valid(), let window, window.attachedSheet == nil else { return }
    let alert = NSAlert()
    alert.messageText = UnwiredMac.shared.catalog.text("reading.printFailed")
    alert.informativeText = UnwiredMac.shared.catalog.text("reading.printFailedDetail")
    alert.beginSheetModal(for: window)
  }

  func cancel() {
    timeout?.cancel()
    view?.navigationDelegate = nil
    view?.stopLoading()
    view = nil
    finish?()
    finish = nil
  }
}
