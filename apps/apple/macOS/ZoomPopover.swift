import MailPresentation
import SwiftUI

/// Message Zoom… for the message it opened for, below More's toolbar group.
/// SwiftUI's popover on the Mac always draws an arrow, which the frames do not.
struct ZoomPopover: NSViewRepresentable {
  let host: DesktopWindow
  let shown: Bool

  func makeNSView(context: Context) -> Anchor { Anchor(host: host) }
  func updateNSView(_ view: Anchor, context: Context) {
    view.show(shown ? host.inbox : nil)
  }
  static func dismantleNSView(_ view: Anchor, coordinator: ()) {
    view.show(nil)
    // The view can go before its popover reports that it closed.
    view.host.zooming = nil
  }

  final class Anchor: NSView, NSPopoverDelegate {
    fileprivate let host: DesktopWindow
    private let edge = NSView()
    private var popover: NSPopover?

    init(host: DesktopWindow) {
      self.host = host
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
      let content = NSHostingController(
        rootView: MacZoomPanel(inbox: inbox) { [host] in host.run($0) })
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
      content.view.window?.setAccessibilityLabel(UnwiredMac.shared.catalog.text("reading.zoomMenu"))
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
      host.zooming = nil
    }
  }
}
