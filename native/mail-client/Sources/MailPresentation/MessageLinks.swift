import MailDomain
import MailEngine
import SwiftUI
import WebKit

/// Lets a person choose a message's links. The document holds no destination, so each link leads to
/// an address that means something only to the app, and the web view never follows it.
public final class MessageLinks: NSObject, WKScriptMessageHandler {
  private static let handler = "focusedLink"
  // WebKit offers a link's menu on iPhone and iPad only for a web address. This reserved name
  // never resolves.
  private static let address = "https://unwired-link.invalid/"
  private weak var view: WKWebView?

  /// The link that a navigation asks for.
  public static func index(in url: URL?) -> Int? {
    guard let url = url?.absoluteString, url.hasPrefix(address) else { return nil }
    return Int(url.dropFirst(address.count))
  }

  public func attach(to view: WKWebView) {
    self.view = view
    view.configuration.userContentController.add(
      self, contentWorld: .defaultClient, name: Self.handler)
  }

  public func stop() {
    view?.configuration.userContentController.removeScriptMessageHandler(
      forName: Self.handler, contentWorld: .defaultClient)
  }

  /// Call once the document has loaded.
  public func offer(_ rich: ReaderBody.Rich) async {
    guard !rich.linkRuns.isEmpty else { return }
    _ = try? await view?.callAsyncJavaScript(
      """
      for (const link of document.querySelectorAll('a[data-link]')) {
        const destination = destinations[link.dataset.link];
        if (destination) {
          link.href = address + link.dataset.link;
          // Dragging would hand out the app's own address.
          link.draggable = false;
          // The help tag names the destination, never what the sender wrote.
          for (const inner of link.querySelectorAll('[title]')) inner.removeAttribute('title');
          link.title = destination;
          continue;
        }
        const text = document.createElement('span');
        for (const { name, value } of link.attributes) {
          if (name !== 'data-link') text.setAttribute(name, value);
        }
        text.append(...link.childNodes);
        link.replaceWith(text);
      }
      // Copied text would carry the app's own addresses.
      document.oncopy = () => {
        const links = [...document.querySelectorAll('a[data-link]')];
        for (const link of links) link.removeAttribute('href');
        setTimeout(() => { for (const link of links) link.href = address + link.dataset.link; });
      };
      // The document takes its whole height, so only the reader can scroll to the focused link.
      document.onfocusin = ({ target }) => {
        if (!target.matches('a:focus-visible')) return;
        const { left, top, width, height } = target.getBoundingClientRect();
        webkit.messageHandlers[name].postMessage([left, top, width, height]);
      };
      """,
      arguments: [
        "destinations": Dictionary(
          uniqueKeysWithValues: rich.offeredLinks.map { (String($0), rich.linkRuns[$0].href) }),
        "address": Self.address, "name": Self.handler,
      ], contentWorld: .defaultClient)
  }

  public func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard let view, let box = message.body as? [Double], box.count == 4 else { return }
    let link = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
      .insetBy(dx: 0, dy: -24)
    #if os(macOS)
      view.scrollToVisible(link)
    #else
      var parent = view.superview
      while let next = parent, !(next is UIScrollView) { parent = next.superview }
      guard let reader = parent as? UIScrollView else { return }
      reader.scrollRectToVisible(reader.convert(link, from: view), animated: true)
    #endif
  }
}

extension EnvironmentValues {
  /// Takes the link that a person chooses in the message's document.
  @Entry public var linkChoice: LinkChoice?
  #if os(iOS)
    @Entry public var openLinkLabel = ""
    @Entry public var copyLinkLabel = ""
  #endif
}

/// Opens the links of one message, and asks first about one that may not be what it seems.
@Observable public final class LinkChoice {
  struct Link {
    let index: Int
    let rich: ReaderBody.Rich
    let reader: MessageReader
    let inspection: LinkInspection
  }

  @ObservationIgnored weak var message: ThreadMessage?
  var asks = false
  /// It stays while its alert closes, so that the alert keeps its text.
  private(set) var link: Link?
  /// Whether the reader still shows the document that the link belongs to.
  var isCurrent: Bool { link.map { shows($0.reader) } ?? false }

  private func shows(_ reader: MessageReader) -> Bool {
    guard let message else { return false }
    return message.presentation === reader && message.body != nil && !message.fallback
  }

  public func choose(_ index: Int, in rich: ReaderBody.Rich, with open: OpenURLAction) {
    guard !asks, let reader = message?.presentation else { return }
    Task {
      guard let inspection = await inspect(index, in: rich), !asks else { return }
      if inspection.warnings.isEmpty {
        if let url = URL(string: inspection.destination) { open(url) }
        return
      }
      link = Link(index: index, rich: rich, reader: reader, inspection: inspection)
      asks = true
    }
  }

  /// What a link leads to, while this device may still show the message.
  public func inspect(_ index: Int, in rich: ReaderBody.Rich) async -> LinkInspection? {
    guard let reader = message?.presentation,
      let inspection = try? await reader.inspectLink(at: index, in: rich), shows(reader)
    else { return nil }
    return inspection
  }

  public static func copy(_ destination: String) {
    #if os(macOS)
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(destination, forType: .string)
    #else
      UIPasteboard.general.string = destination
    #endif
  }
}

/// Shows a suspicious link's whole destination, and what is wrong with it, before it opens.
struct LinkConfirmation: ViewModifier {
  @Bindable var choice: LinkChoice
  let catalog: InterfaceCatalog
  @Environment(\.openURL) private var openURL

  func body(content: Content) -> some View {
    content.alert(catalog.text("messageBody.cautionTitle"), isPresented: $choice.asks) {
      Button(catalog.text("common.cancel"), role: .cancel) {}
        // iPhone and iPad would fill a default action in system blue.
        #if os(macOS)
          .keyboardShortcut(.defaultAction)
        #endif
      Button(catalog.text("messageBody.copyLink")) { use(LinkChoice.copy) }
      Button(catalog.text("messageBody.proceed"), role: .destructive) {
        use { if let url = URL(string: $0) { openURL(url) } }
      }
    } message: {
      if let link = choice.link { Text(verbatim: message(link.inspection)) }
    }
    .dialogIcon(Image(systemName: "exclamationmark.shield"))
    .onChange(of: choice.isCurrent) { if !$1 { choice.asks = false } }
  }

  private func message(_ link: LinkInspection) -> String {
    let warnings = LinkInspection.Warning.allCases.filter(link.warnings.contains).map {
      catalog.text(
        "messageBody.warning", values: ["warning": catalog.text("linkWarnings.\($0.rawValue)")])
    }
    return ([catalog.text("messageBody.cautionLink")] + warnings + ["", link.destination])
      .joined(separator: "\n")
  }

  private func use(_ action: @escaping (String) -> Void) {
    guard let link = choice.link else { return }
    Task {
      if let link = await choice.inspect(link.index, in: link.rich) { action(link.destination) }
    }
  }
}
