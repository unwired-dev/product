import Observation
import SwiftUI
import WebKit

/// Where the reader's one scroll shows a message's document. The document takes its whole height
/// and never scrolls up or down by itself.
@Observable public final class DocumentViewport {
  /// The document's height once laid out, which stays while its web view is away.
  private(set) var height: CGFloat?
  /// The part of the document on screen, in its own coordinates. It can lie outside the document.
  @ObservationIgnored public internal(set) var visible: ClosedRange<CGFloat> = 0...0 {
    didSet {
      // A new screen height changes how far around it images may load, so it is told at once.
      let height = visible.upperBound - visible.lowerBound, step = max(1, height / 4)
      guard
        abs(height - (reported.upperBound - reported.lowerBound)) > 0.01
          || abs(visible.lowerBound - reported.lowerBound) >= step
          || abs(visible.upperBound - reported.upperBound) >= step
      else { return }
      reported = visible
      moved?(visible)
    }
  }
  @ObservationIgnored private var reported: ClosedRange<CGFloat> = 0...0
  /// Tells the web view's host after each quarter of a page, and after each new screen height.
  @ObservationIgnored public var moved: ((ClosedRange<CGFloat>) -> Void)? {
    // A new host starts from the visible part.
    didSet { reported = visible }
  }
  /// Moves the reader with what it shows, by the distance that text moved inside the document.
  @ObservationIgnored var hold: ((CGFloat) -> Void)?

  /// Everything below `edge` moved by `distance`.
  func resize(to height: CGFloat, moving distance: CGFloat, below edge: CGFloat) {
    if self.height != height { self.height = height }
    if distance != 0, edge <= visible.lowerBound { hold?(distance) }
  }
}

extension EnvironmentValues {
  @Entry public var documentViewport: DocumentViewport?
}

/// Only the app supplies code. Keep the range and the message itself in WebKit's isolated world.
public final class MessageLayout: NSObject, WKScriptMessageHandler {
  private static let handler = "documentLayout"
  private weak var view: WKWebView?
  private weak var viewport: DocumentViewport?

  public func attach(to view: WKWebView, in viewport: DocumentViewport?) {
    self.view = view
    self.viewport = viewport
    view.configuration.userContentController.add(
      self, contentWorld: .defaultClient, name: Self.handler)
  }

  public func stop() {
    view?.configuration.userContentController.removeScriptMessageHandler(
      forName: Self.handler, contentWorld: .defaultClient)
    viewport = nil
  }

  /// Lays the document out, and again whenever its width or an image changes. A new scale keeps the
  /// text at the top of the screen in place.
  public func apply(scale: CGFloat, fitWide: Bool) async throws {
    let top = viewport?.visible.lowerBound ?? 0
    let measured = try await view?.callAsyncJavaScript(
      """
      const root = document.documentElement, body = document.body;
      const layout = (top) => {
        let mark, image, element;
        for (let x = 1; top > 0 && x < root.clientWidth; x++) {
          const hit = document.elementFromPoint(x, top + 1);
          const picture = hit?.closest('img, [data-remote]');
          if (picture) {
            image ??= picture;
            continue;
          }
          if (hit && hit !== root && hit !== body) element ??= hit;
          const range = document.caretRangeFromPoint(x, top + 1);
          if (range?.startContainer.nodeType !== Node.TEXT_NODE ||
              range.startOffset >= range.startContainer.length) continue;
          range.setEnd(range.startContainer, range.startOffset + 1);
          // Allow line leading, but not text on a tall image’s distant baseline.
          const rect = range.getBoundingClientRect();
          const leading = rect.height / 2;
          if (rect.height && rect.top <= top + 1 + leading && rect.bottom >= top + 1 - leading) {
            mark = range;
            break;
          }
        }
        // A wrapping container can grow below its image when the text reflows.
        const anchor = mark ?? image ?? element;
        const before = anchor?.getBoundingClientRect();
        body.style.zoom = String(scale);
        body.style.transform = '';
        body.style.width = '';
        body.style.minWidth = '';
        root.style.overflowX = fit ? 'hidden' : '';
        root.style.overflowY = 'hidden';
        root.style.height = '0';
        body.style.display = 'flow-root';
        if (fit && root.scrollWidth > root.clientWidth) {
          body.style.width = 'fit-content';
          body.style.minWidth = '100%';
          const ratio = root.clientWidth / root.scrollWidth;
          body.style.transformOrigin = 'top left';
          body.style.transform = 'scale(' + ratio + ')';
        }
        if (!before) return 0;
        const after = anchor.getBoundingClientRect();
        const fraction = mark || !before.height ? 0 : (top + 1 - before.top) / before.height;
        return after.top - before.top + fraction * (after.height - before.height);
      };
      // The last paragraph's margin belongs to the reader's own spacing.
      const height = () => {
        let last = body, margin = 0, beside = 0;
        // A cell or another element beside the last one can reach further down.
        while ((last = last.lastElementChild) && !last.nextSibling?.textContent.trim()) {
          margin = Math.max(margin, parseFloat(getComputedStyle(last).marginBottom) || 0);
          if (last.tagName === 'TABLE') break;
          for (const other of last.parentElement.children) {
            if (other !== last) beside = Math.max(beside, other.getBoundingClientRect().bottom);
          }
        }
        const box = body.getBoundingClientRect();
        const bar = window.innerHeight - root.clientHeight;
        const end = box.bottom - margin * (box.width / body.offsetWidth || 1);
        return Math.max(1, end, beside) + bar;
      };
      const report = (moved, edge) => {
        const size = height();
        if (!Number.isFinite(size)) return false;
        webkit.messageHandlers[name].postMessage([size, moved, edge]);
        globalThis.reportNear?.();
        return true;
      };
      // An element that changed its size moves what is below its old bottom.
      globalThis.arrange = (element, bottom) => {
        if (!root.clientWidth) return;
        layout(0);
        report(element ? element.getBoundingClientRect().bottom - bottom : 0, bottom ?? 0);
      };
      window.onresize = () => arrange();
      return !root.clientWidth || report(layout(top), 0);
      """, arguments: ["scale": scale, "fit": fitWide, "top": top, "name": Self.handler],
      contentWorld: .defaultClient)
    guard view == nil || measured as? Bool == true else { throw LayoutError.invalid }
  }

  public func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard let layout = message.body as? [Double], layout.count == 3 else { return }
    viewport?.resize(to: layout[0].rounded(.up), moving: layout[1], below: layout[2])
  }

  private enum LayoutError: Error { case invalid }
}
