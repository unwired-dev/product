import MailEngine
import MailPresentation
import SwiftUI

/// A panel for the open message, below the reader's last toolbar group.
/// SwiftUI's popover on the Mac always draws an arrow, which the frames do not.
struct ReaderPopover<Panel: View>: NSViewRepresentable {
  let host: DesktopWindow
  /// The window's message that the panel is open for.
  let message: ReferenceWritableKeyPath<DesktopWindow, MailboxProjection.ID?>
  let shown: Bool
  let label: String
  let panel: (MacInbox) -> Panel

  func makeNSView(context: Context) -> Anchor { Anchor(self) }
  func updateNSView(_ view: Anchor, context: Context) {
    view.show(shown ? host.inbox : nil)
  }
  static func dismantleNSView(_ view: Anchor, coordinator: ()) {
    view.show(nil)
    // The view can go before its popover reports that it closed.
    view.source.host[keyPath: view.source.message] = nil
  }

  final class Anchor: NSView, NSPopoverDelegate {
    fileprivate let source: ReaderPopover
    private let edge = NSView()
    private var popover: NSPopover?

    init(_ source: ReaderPopover) {
      self.source = source
      super.init(frame: .zero)
      addSubview(edge)
    }
    required init?(coder: NSCoder) { nil }

    func show(_ inbox: MacInbox?) {
      guard let inbox, window != nil else {
        popover?.close()
        return
      }
      guard popover == nil else { return }
      let next = NSPopover()
      let content = NSHostingController(rootView: source.panel(inbox))
      // A resize would place the popover again and bring the arrow back.
      content.sizingOptions = []
      next.contentViewController = content
      next.contentSize = content.sizeThatFits(in: NSSize(width: 300, height: 600))
      next.behavior = .transient
      next.delegate = self
      popover = next
      place()
      next.show(relativeTo: edge.bounds, of: edge, preferredEdge: .minY)
      // NSPopover has no property to hide its arrow. Without a rect to point at, it drops the
      // arrow and stays where it opened.
      next.positioningRect = .zero
      content.view.window?.setAccessibilityLabel(source.label)
    }

    /// Centers the popover on the toolbar group, 16pt inside the window as the toolbar is.
    private func place() {
      guard let popover, let content = window?.contentView else { return }
      let inset = 16 + popover.contentSize.width / 2
      let middle = convert(bounds, to: content).midX
      let placed = max(min(middle, content.bounds.maxX - inset), content.bounds.minX + inset)
      edge.frame = NSRect(
        x: placed - middle, y: isFlipped ? bounds.maxY : 0, width: bounds.width, height: 1)
    }

    func popoverDidClose(_ notification: Notification) {
      popover = nil
      source.host[keyPath: source.message] = nil
    }
  }
}
