#if REGISTRATION
  import AppKit

  /// Keep the same clipboard lifetime and printing restrictions as the maintained Mac client.
  enum RecoveryKeyOutput {
    static func copy(_ key: String) -> Bool {
      let board = NSPasteboard.general
      let item = NSPasteboardItem()
      guard item.setString(key, forType: .string),
        item.setString("", forType: .init("org.nspasteboard.ConcealedType"))
      else { return false }
      let revision = board.prepareForNewContents(with: .currentHostOnly)
      guard board.writeObjects([item]) else { return false }
      let clear: @MainActor @Sendable () -> Void = {
        if board.changeCount == revision { board.clearContents() }
      }
      let quitting = NotificationCenter.default.addObserver(
        forName: NSApplication.willTerminateNotification, object: nil, queue: .main
      ) { _ in MainActor.assumeIsolated(clear) }
      Task {
        try? await Task.sleep(for: .seconds(120))
        NotificationCenter.default.removeObserver(quitting)
        clear()
      }
      return true
    }

    private final class Page: NSTextView {
      override var pageHeader: NSAttributedString { NSAttributedString() }
      override var pageFooter: NSAttributedString { NSAttributedString() }
    }

    static func printKey(_ contents: String, in window: NSWindow) {
      guard window.isKeyWindow, window.attachedSheet == nil,
        let info = NSPrintInfo.shared.copy() as? NSPrintInfo
      else { return }
      info.horizontalPagination = .fit
      info.verticalPagination = .fit
      info.isVerticallyCentered = false
      let width = info.paperSize.width - info.leftMargin - info.rightMargin
      let page = Page(frame: NSRect(x: 0, y: 0, width: width, height: 1))
      page.string = contents
      page.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
      page.appearance = NSAppearance(named: .aqua)
      page.sizeToFit()
      let operation = NSPrintOperation(view: page, printInfo: info)
      operation.jobTitle = contents.components(separatedBy: "\n")[0]
      operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }
  }
#endif
