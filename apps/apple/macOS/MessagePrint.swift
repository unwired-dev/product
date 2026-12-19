import AppKit
import UniformTypeIdentifiers
import WebKit

/// The print renderer has no navigation, script, credentials or persistent website data.
final class MessagePrint: NSObject, WKNavigationDelegate {
  private weak var window: NSWindow?
  private var view: WKWebView?
  private var valid: () -> Bool = { false }
  private var finish: (() -> Void)?
  private var timeout: Task<Void, Never>?
  private var panel: NSSavePanel?
  /// Where Export as PDF… saves the page. Nil when it prints.
  private var destination: URL?
  /// AppKit writes the PDF here first: it explains a failed write with an alert of its own.
  private let draft = URL.temporaryDirectory.appending(path: UUID().uuidString + ".pdf")

  private var subject = ""

  /// Prints the page, or saves it as a PDF where the person chooses. `subject` names either.
  func start(
    _ html: String, window: NSWindow, subject: String, exporting: Bool,
    valid: @escaping () -> Bool, finish: @escaping () -> Void
  ) {
    self.window = window
    self.valid = valid
    self.finish = finish
    self.subject = subject
    guard exporting else { load(html); return }
    let panel = NSSavePanel()
    self.panel = panel
    panel.allowedContentTypes = [.pdf]
    // A file name cannot hold a slash or a colon. A subject such as "Contract.docx" keeps its
    // own ending before the PDF's.
    let name = subject.components(separatedBy: CharacterSet(charactersIn: "/:")).joined(
      separator: "-")
    panel.nameFieldStringValue =
      name.isEmpty || name.lowercased().hasSuffix(".pdf") ? name : name + ".pdf"
    panel.beginSheetModal(for: window) { [weak self] response in
      guard let self, self.panel === panel else { return }
      self.panel = nil
      // The sheet is still up here, and a failure needs one of its own.
      panel.orderOut(nil)
      guard response == .OK, let url = panel.url, self.valid() else { cancel(); return }
      destination = url
      load(html)
    }
  }

  private func load(_ html: String) {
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
    // A copy keeps the person's paper, which an export shows no panel to choose.
    guard valid(), let window, window.attachedSheet == nil,
      let info = NSPrintInfo.shared.copy() as? NSPrintInfo
    else { cancel(); return }
    timeout?.cancel()
    if destination != nil {
      info.jobDisposition = .save
      info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = draft
      info.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] = false
    }
    info.isHorizontallyCentered = false
    info.isVerticallyCentered = false
    info.horizontalPagination = .fit
    let operation = view.printOperation(with: info)
    // WebKit's printing view starts with a zero frame, which the print panel can trap on.
    operation.view?.frame = view.bounds
    operation.jobTitle = subject
    operation.showsPrintPanel = destination == nil
    operation.showsProgressPanel = destination == nil
    // The operation does not keep its delegate, and the window can drop it before this ends.
    operation.runModal(
      for: window, delegate: self, didRun: #selector(done(_:success:context:)),
      contextInfo: Unmanaged.passRetained(self).toOpaque())
  }

  // WebKit prints on its own thread, where AppKit may call this.
  @objc private nonisolated func done(
    _ operation: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?
  ) {
    Task { @MainActor in
      defer { try? FileManager.default.removeItem(at: draft) }
      // A cancelled print is not a failure. A PDF that was not written is.
      guard let destination, valid() else { cancel(); return }
      do {
        guard success else { throw CocoaError(.fileWriteUnknown) }
        // The page is done, so WebKit ending during a slow save is no failure.
        view?.navigationDelegate = nil
        try await save(draft, to: destination)
        cancel()
      } catch { fail() }
    }
    if let context { Unmanaged<MessagePrint>.fromOpaque(context).release() }
  }

  private nonisolated let disk = DispatchQueue(label: "dev.unwired.export-pdf")

  /// A chosen network share or removable disk can be slow, so this blocks only its own queue.
  private nonisolated func save(_ draft: URL, to destination: URL) async throws {
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
      disk.async {
        done.resume(
          with: Result { try Data(contentsOf: draft).write(to: destination, options: .atomic) })
      }
    }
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
    let key = destination == nil ? "reading.printFailed" : "reading.exportPDFFailed"
    alert.messageText = UnwiredMac.shared.catalog.text(key)
    alert.informativeText = UnwiredMac.shared.catalog.text(key + "Detail")
    alert.beginSheetModal(for: window)
  }

  func cancel() {
    timeout?.cancel()
    let panel = panel
    self.panel = nil
    panel?.cancel(nil)
    view?.navigationDelegate = nil
    view?.stopLoading()
    view = nil
    finish?()
    finish = nil
  }
}
