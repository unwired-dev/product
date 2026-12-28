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
      moving = 0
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
  /// How far the text has moved since then. The reader follows only with its next layout.
  @ObservationIgnored private var moving: CGFloat = 0
  /// Where the text that the screen shows is now.
  var reading: ClosedRange<CGFloat> { visible.lowerBound + moving...visible.upperBound + moving }
  /// Tells the web view's host after each quarter of a page, and after each new screen height.
  @ObservationIgnored public var moved: ((ClosedRange<CGFloat>) -> Void)? {
    // A new host starts from the visible part.
    didSet { reported = visible }
  }
  /// Moves the reader with what it shows, by the distance that text moved inside the document.
  @ObservationIgnored var hold: ((CGFloat) -> Void)?

  /// The text at the top of the screen moved by `distance`.
  func resize(to height: CGFloat, moving distance: CGFloat) {
    if self.height != height { self.height = height }
    guard distance != 0 else { return }
    moving += distance
    hold?(distance)
  }
}

extension EnvironmentValues {
  @Entry public var documentViewport: DocumentViewport?
}

/// Only the app supplies code. Keep the range and the message itself in WebKit's isolated world.
public final class MessageLayout: NSObject, WKScriptMessageHandlerWithReply {
  private static let handler = "documentLayout"
  private weak var view: WKWebView?
  private weak var viewport: DocumentViewport?

  public func attach(to view: WKWebView, in viewport: DocumentViewport?) {
    self.view = view
    self.viewport = viewport
    view.configuration.userContentController.addScriptMessageHandler(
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
    let top = viewport?.reading.lowerBound ?? 0
    let measured = try await view?.callAsyncJavaScript(
      """
      const root = document.documentElement, body = document.body;
      // The text on a line, or else what is there.
      const find = (y, step) => {
        let image, element;
        for (let x = 1; x < root.clientWidth; x += step) {
          const hit = document.elementFromPoint(x, y);
          const picture = hit?.closest('img, [data-remote]');
          if (picture) {
            image ??= picture;
            continue;
          }
          if (hit && hit !== root && hit !== body) element ??= hit;
          const range = document.caretRangeFromPoint(x, y);
          if (range?.startContainer.nodeType !== Node.TEXT_NODE ||
              range.startOffset >= range.startContainer.length) continue;
          range.setEnd(range.startContainer, range.startOffset + 1);
          // Allow line leading, but not text on a tall image’s distant baseline.
          const rect = range.getBoundingClientRect();
          const leading = rect.height / 2;
          if (rect.height && rect.top <= y + leading && rect.bottom >= y - leading) {
            return { mark: range };
          }
        }
        return { image, element };
      };
      // Right-to-left content reaches out on the left, where nothing scrolls.
      const reach = () => {
        let left = 0;
        for (const element of body.querySelectorAll('*')) {
          left = Math.min(left, element.getBoundingClientRect().left + scrollX);
        }
        if (left > -1) left = 0;
        return { left, width: root.scrollWidth - left };
      };
      const fill = () => {
        body.style.transform = '';
        body.style.width = '';
        body.style.minWidth = '';
        if (!fit || reach().width <= root.clientWidth) return;
        body.style.width = 'fit-content';
        body.style.minWidth = '100%';
        const { left, width } = reach();
        body.style.transformOrigin = 'top left';
        body.style.transform =
          'scale(' + root.clientWidth / width + ') translateX(' + -left / scale + 'px)';
      };
      const layout = (top) => {
        const { mark, image, element } = top > 0 ? find(top + 1, 1) : {};
        // A wrapping container can grow below its image when the text reflows.
        const anchor = mark ?? image ?? element;
        const before = anchor?.getBoundingClientRect();
        const zoomed = body.style.zoom !== String(scale);
        body.style.zoom = String(scale);
        root.style.overflowX = fit ? 'hidden' : '';
        root.style.overflowY = 'hidden';
        root.style.height = '0';
        body.style.display = 'flow-root';
        fill();
        // Larger text leaves a placeholder's share of the line less room for its label.
        if (zoomed && globalThis.sizeSlots) {
          sizeSlots();
          fill();
        }
        if (!before) return 0;
        const after = anchor.getBoundingClientRect();
        const fraction = mark || !before.height ? 0 : (top + 1 - before.top) / before.height;
        return after.top - before.top + fraction * (after.height - before.height);
      };
      // The last paragraph's margin belongs to the reader's own spacing.
      // Only layout knows which margins take room, so measure without them.
      const height = () => {
        const margins = [];
        let last = body;
        while ((last = last.lastElementChild) && !last.nextSibling?.textContent.trim()) {
          margins.push([last, last.getAttribute('style')]);
          last.style.setProperty('margin-bottom', '0', 'important');
          if (last.tagName === 'TABLE') break;
        }
        let end = body.getBoundingClientRect().bottom;
        for (const [element, style] of margins) {
          if (style === null) element.removeAttribute('style');
          else element.setAttribute('style', style);
        }
        // Content that inherited one of these margins lies lower with it back.
        const range = document.createRange(), deepest = margins.at(-1)?.[0];
        for (const [element] of margins) {
          for (const node of element.parentNode.childNodes) {
            if (node === element && node !== deepest) continue;
            range.selectNode(node);
            end = Math.max(end, range.getBoundingClientRect().bottom);
          }
        }
        return Math.max(1, end) + window.innerHeight - root.clientHeight;
      };
      const report = (moved) => {
        const size = height();
        if (!Number.isFinite(size)) return false;
        webkit.messageHandlers[name].postMessage([size, moved]);
        globalThis.reportNear?.();
        return true;
      };
      // Changes an element and keeps the text at the top of the screen in place. Between two lines
      // that is the next one, unless the element is on the screen itself. The change can return the
      // element that takes its place.
      const arrange = async (element, change) => {
        const [top, end] = await webkit.messageHandlers[name].postMessage([]);
        const place = (box) => box.getBoundingClientRect();
        const bottom = place(element).bottom, above = bottom <= top;
        let mark = top > 0 ? find(top + 1, 1).mark : undefined;
        for (let y = top + 9; above && !mark && y < end; y += 8) mark = find(y, 8).mark;
        const before = mark && place(mark).top;
        const changed = change() ?? element;
        if (!root.clientWidth) return;
        layout(0);
        report(mark ? place(mark).top - before : above ? place(changed).bottom - bottom : 0);
      };
      // Each change starts from where the one before it left the text.
      let turn = Promise.resolve();
      globalThis.arrange = (element, change) => {
        if (element) return turn = turn.catch(() => {}).then(() => arrange(element, change));
        if (!root.clientWidth) return;
        layout(0);
        report(0);
      };
      window.onresize = () => globalThis.arrange();
      return !root.clientWidth || report(layout(top));
      """, arguments: ["scale": scale, "fit": fitWide, "top": top, "name": Self.handler],
      contentWorld: .defaultClient)
    guard view == nil || measured as? Bool == true else { throw LayoutError.invalid }
  }

  public func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage,
    replyHandler: @escaping @MainActor (Any?, String?) -> Void
  ) {
    if let layout = message.body as? [Double], layout.count == 2 {
      viewport?.resize(to: layout[0].rounded(.up), moving: layout[1])
    }
    // An arrangement asks where the text is just before it changes anything.
    let reading = viewport?.reading ?? 0...0
    replyHandler([reading.lowerBound, reading.upperBound], nil)
  }

  private enum LayoutError: Error { case invalid }
}
