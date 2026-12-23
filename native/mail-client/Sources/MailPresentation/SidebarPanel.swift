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
    content
      #if os(macOS)
        // The title bar's scroll edge effect would blur the panel's rim.
        .mask { Color.black.padding(.horizontal, MailSpacing.s).padding(.top, -MailSpacing.xs) }
      #else
        // Rows that scroll under the panel's own title bar stay inside its rim.
        .mask {
          shape.inset(by: 1).padding(MailSpacing.s).ignoresSafeArea(edges: [.horizontal, .bottom])
        }
      #endif
      .background {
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
          shape.fill(colors.content)
            .shadow(color: colors.largeGlassShadow, radius: 8 * scale, y: 4 * scale)
            .padding(MailSpacing.s)
            // The column cuts the shadow off, so it fades toward that edge.
            .mask {
              HStack(spacing: 0) {
                Color.black
                LinearGradient(
                  colors: [.black, .black.opacity(0.4)], startPoint: .leading, endPoint: .trailing
                )
                .frame(width: MailSpacing.s)
              }
            }
            .ignoresSafeArea(edges: edges)
          shape.fill(fill)
            .glassEffect(in: shape)
            // The system's own rim and shadow differ from the frames'.
            .clipShape(shape)
            .overlay {
              let outline = RoundedRectangle(cornerRadius: 18 * scale + 1)
              ZStack {
                outline.strokeBorder(colors.sidebarRim)
                VStack {
                  highlight(colors, from: .top)
                  Spacer()
                  highlight(colors, from: .bottom)
                }
                .clipShape(outline)
              }
              .padding(-1)
            }
            .padding(MailSpacing.s)
            .ignoresSafeArea(edges: edges)
        }
      }
  }

  /// Lightens the rim's first point by half, then the panel's edge fully.
  private func highlight(_ colors: MailColors, from edge: UnitPoint) -> some View {
    let color = colors.sidebarHighlight
    return LinearGradient(
      stops: [
        .init(color: color.opacity(0.5), location: 0),
        .init(color: color.opacity(0.5), location: 0.125),
        .init(color: color, location: 0.125), .init(color: color, location: 0.5),
        .init(color: color.opacity(0), location: 1),
      ], startPoint: edge, endPoint: edge == .top ? .bottom : .top
    )
    .frame(height: 8)
  }
}

#if os(macOS)
  extension View {
    /// Moves the window's close, minimize and zoom buttons, as one group, to the frames' place.
    /// `origin` is the close button's, from the window's top leading corner.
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
        NotificationCenter.default.removeObserver(
          self, name: NSView.frameDidChangeNotification, object: nil)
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
        let mirrored = window.windowTitlebarLayoutDirection == .rightToLeft
        for (index, button) in buttons.enumerated() {
          let leading = origin.x + CGFloat(index) * 23
          let point = bar.convert(
            CGPoint(
              x: mirrored ? window.frame.width - leading - button.frame.width : leading,
              y: window.frame.height - origin.y - close.frame.height), from: nil)
          if button.frame.origin != point { button.setFrameOrigin(point) }
        }
      }
    }
  }
#endif
