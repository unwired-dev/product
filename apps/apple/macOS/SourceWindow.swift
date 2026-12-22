import AppKit
import MailPresentation
import SwiftUI

/// One message's Raw Message Source. It is not a `DesktopWindow`, so the message commands and the
/// Command Palette are off while it has the focus. Closing it drops the source.
final class SourceWindow: NSObject, NSWindowDelegate {
  let source: MacMessageSource
  let window: NSWindow
  private let closed: (SourceWindow) -> Void

  init(_ source: MacMessageSource, title: String, closed: @escaping (SourceWindow) -> Void) {
    self.source = source
    self.closed = closed
    let size = NSSize(width: 760, height: 640)
    window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    super.init()
    window.title = title
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.toolbarStyle = .unified
    // An empty toolbar gives the title bar its full height, where the view draws its header.
    window.toolbar = NSToolbar()
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    window.isExcludedFromWindowsMenu = true
    window.delegate = self
    let controller = NSHostingController(
      rootView: SourceContent(source: source) { [weak self] in self?.window.close() })
    controller.sizingOptions = []
    window.contentViewController = controller
    window.contentMinSize = NSSize(width: 640, height: 420)
    window.setContentSize(size)
    window.center()
  }

  func windowWillClose(_ notification: Notification) {
    window.contentViewController = nil
    closed(self)
  }
}

private struct SourceContent: View {
  let source: MacMessageSource
  let close: () -> Void

  var body: some View {
    MacSourceView(source: source)
      // Signing out or replacing the mailboxes ends every reader, as losing this device does.
      .onChange(of: MacRuntime.shared.mail.map(ObjectIdentifier.init)) { close() }
      .task { if await source.revocation() { close() } }
  }
}
