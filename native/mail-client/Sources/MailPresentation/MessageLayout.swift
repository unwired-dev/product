import WebKit

/// Only the app supplies code. Keep the range and the message itself in WebKit's isolated world.
public enum MessageLayout {
  public static func apply(to view: WKWebView, scale: CGFloat, fitWide: Bool) async throws {
    let measured = try await view.callAsyncJavaScript(
      """
      const root = document.documentElement, body = document.body;
      const layout = () => {
        if (!root.clientWidth) return true;
        let mark, image, element;
        for (let x = 1; window.scrollY > 0 && x < root.clientWidth; x++) {
          const hit = document.elementFromPoint(x, 1);
          const picture = hit?.closest('img, [data-remote]');
          if (picture) {
            image ??= picture;
            continue;
          }
          if (hit && hit !== root && hit !== body) element ??= hit;
          const range = document.caretRangeFromPoint(x, 1);
          if (range?.startContainer.nodeType !== Node.TEXT_NODE ||
              range.startOffset >= range.startContainer.length) continue;
          range.setEnd(range.startContainer, range.startOffset + 1);
          // Allow line leading, but not text on a tall image’s distant baseline.
          const rect = range.getBoundingClientRect();
          const leading = rect.height / 2;
          if (rect.height && rect.top <= 1 + leading && rect.bottom >= 1 - leading) {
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
        root.style.height = fit ? '0' : '';
        body.style.display = fit ? 'flow-root' : '';
        if (fit && root.scrollWidth > root.clientWidth) {
          body.style.width = 'fit-content';
          body.style.minWidth = '100%';
          const ratio = root.clientWidth / root.scrollWidth;
          body.style.transformOrigin = 'top left';
          body.style.transform = 'scale(' + ratio + ')';
        }
        if (before) {
          const after = anchor.getBoundingClientRect();
          const fraction = mark || !before.height ? 0 : (1 - before.top) / before.height;
          window.scrollBy(0, after.top - before.top + fraction * (after.height - before.height));
        }
        return Number.isFinite(body.getBoundingClientRect().height);
      };
      window.onresize = layout;
      return layout();
      """, arguments: ["scale": scale, "fit": fitWide], contentWorld: .defaultClient)
    guard measured as? Bool == true else { throw LayoutError.invalid }
  }

  private enum LayoutError: Error { case invalid }
}
