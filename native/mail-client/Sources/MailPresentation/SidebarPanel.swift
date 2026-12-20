import SwiftUI

extension View {
  /// Draws a split view's sidebar as the frames' inset glass panel. The system's own column is
  /// flush with the window's edges, and no option insets it (#4411).
  public func sidebarPanel(scale: CGFloat = 1) -> some View {
    modifier(SidebarPanel(scale: scale))
  }
}

private struct SidebarPanel: ViewModifier {
  let scale: CGFloat
  @Environment(\.colorScheme) private var scheme

  func body(content: Content) -> some View {
    let colors = MailColors(scheme: scheme)
    let shape = RoundedRectangle(cornerRadius: 18 * scale)
    content.background {
      #if os(macOS)
        let fill = colors.macSidebar
        let edges = Edge.Set.all
      #else
        // Its top stays below the status bar.
        let fill = colors.panel
        let edges: Edge.Set = [.horizontal, .bottom]
      #endif
      ZStack {
        colors.content.ignoresSafeArea()
        Color.clear
          .background(fill, in: shape)
          .glassEffect(in: shape)
          #if os(iOS)
            // The column would cut off iPadOS's own wider shadow.
            .clipShape(shape)
          #endif
          .shadow(color: colors.largeGlassShadow, radius: 8 * scale, y: 4 * scale)
          .padding(MailSpacing.s)
          .ignoresSafeArea(edges: edges)
      }
    }
  }
}

#if os(macOS)
  extension View {
    /// Moves the window's close, minimize and zoom buttons, as one group, to the frames' place.
    /// `origin` is the close button's, from the window's top left corner.
    public func windowButtons(at origin: CGPoint) -> some View {
      background(WindowButtons(origin: origin))
    }
  }

  private struct WindowButtons: NSViewRepresentable {
    let origin: CGPoint

    func makeNSView(context: Context) -> Placer { Placer() }

    func updateNSView(_ view: Placer, context: Context) {
      view.origin = origin
      view.needsLayout = true
    }

    /// AppKit puts the buttons back whenever it lays out the title bar, so this follows their
    /// frames. It waits for a layout pass: AppKit overrides a move made while it sets a frame.
    final class Placer: NSView {
      var origin = CGPoint.zero

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        for button in buttons {
          button.postsFrameChangedNotifications = true
          NotificationCenter.default.addObserver(
            self, selector: #selector(moved), name: NSView.frameDidChangeNotification,
            object: button)
        }
        needsLayout = true
      }

      @objc private func moved() { needsLayout = true }

      private var buttons: [NSButton] {
        [.closeButton, .miniaturizeButton, .zoomButton].compactMap {
          window?.standardWindowButton($0)
        }
      }

      override func layout() {
        super.layout()
        // In full screen the buttons belong to the menu bar's own title bar.
        guard let window, !window.styleMask.contains(.fullScreen), let close = buttons.first,
          let bar = close.superview
        else { return }
        let target = bar.convert(
          CGPoint(x: origin.x, y: window.frame.height - origin.y - close.frame.height), from: nil)
        for (index, button) in buttons.enumerated() {
          let point = CGPoint(x: target.x + CGFloat(index) * 23, y: target.y)
          if button.frame.origin != point { button.setFrameOrigin(point) }
        }
      }
    }
  }
#endif
