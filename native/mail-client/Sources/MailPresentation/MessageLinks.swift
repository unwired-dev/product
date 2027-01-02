import MailDomain
import MailEngine
import SwiftUI
import WebKit

/// Lets a person choose a message's links. The document holds no destination, so each link leads to
/// an address that means something only to the app, and the web view never follows it.
public final class MessageLinks: NSObject, WKScriptMessageHandler {
  private static let handler = "messageLink"
  // WebKit offers a link's menu on iPhone and iPad only for a web address. This reserved name
  // never resolves.
  private static let address = "https://unwired-link.invalid/"
  private weak var view: WKWebView?
  #if os(iOS)
    /// Lasts while a link has the keyboard focus, until a person scrolls or its page changes size.
    private var following: [NSKeyValueObservation] = []
  #endif
  /// Takes the link under the pointer, or nil once it leaves.
  public var pointed: (Int?) -> Void = { _ in }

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
    // A page that goes away cannot say that the pointer left its link.
    pointed(nil)
    #if os(iOS)
      following = []
    #endif
    view?.configuration.userContentController.removeScriptMessageHandler(
      forName: Self.handler, contentWorld: .defaultClient)
  }

  /// Call once the document has loaded. The name is for a link that shows only images without a
  /// description. VoiceOver would read the app's own address instead.
  public func offer(_ rich: ReaderBody.Rich, naming unnamed: String) async {
    _ = try? await view?.callAsyncJavaScript(
      """
      // As hasVisibleText.
      const visible = /[^\\s\\p{Cf}\\p{Mn}\\p{Cc}]/u;
      for (const link of document.querySelectorAll('a[data-link]')) {
        if (offered.includes(Number(link.dataset.link))) {
          link.href = address + link.dataset.link;
          // Dragging would hand out the app's own address.
          link.draggable = false;
          // A small placeholder hides its description, which then names the loaded image.
          const images = [...link.querySelectorAll('img, [data-remote]')];
          const texts = [link.innerText, ...images.map((image) => image.alt || image.textContent)];
          if (!texts.some((text) => visible.test(text))) link.ariaLabel = unnamed;
          // The app's help tag names the destination. The sender's own must not stand in for it.
          for (const inner of link.querySelectorAll('[title]')) inner.removeAttribute('title');
          for (let box = link; box; box = box.parentElement) box.removeAttribute('title');
          link.onmouseenter = () => webkit.messageHandlers[name].postMessage(
            Number(link.dataset.link));
          link.onmouseleave = () => webkit.messageHandlers[name].postMessage(null);
          continue;
        }
        const text = document.createElement('span');
        for (const { name, value } of link.attributes) {
          if (name !== 'data-link') text.setAttribute(name, value);
        }
        for (const line of link.querySelectorAll('.link-underline')) {
          line.replaceWith(...line.childNodes);
        }
        text.append(...link.childNodes);
        for (const { style } of [text, ...text.querySelectorAll('[style]')]) {
          if (style.textDecorationLine === 'underline') style.removeProperty('text-decoration-line');
        }
        link.replaceWith(text);
      }
      // Copied text would carry the app's own addresses, and the lines under its dates.
      document.oncopy = () => {
        const links = [...document.querySelectorAll('a[data-link]')];
        const dates = [...document.querySelectorAll('unwired-date')];
        for (const link of links) link.removeAttribute('href');
        for (const date of dates) date.style.textDecoration = '';
        setTimeout(() => {
          for (const link of links) link.href = address + link.dataset.link;
          for (const date of dates) date.style.textDecoration = date.dataset.line;
        });
      };
      // The document takes its whole height, so only the reader can scroll to the focused link.
      document.addEventListener('focusin', ({ target }) => {
        if (!target.matches('a:focus-visible, unwired-date:focus-visible')) return;
        const { left, top, width, height } = target.getBoundingClientRect();
        // Where the link is on the page, which a pinch lets a person scroll.
        const page = document.documentElement.getBoundingClientRect();
        webkit.messageHandlers[name].postMessage([left - page.left, top - page.top, width, height]);
      });
      // Also when the focus leaves the page.
      document.addEventListener('blur', () => webkit.messageHandlers[name].postMessage([]), true);
      """,
      arguments: [
        "offered": rich.offeredLinks.sorted(), "address": Self.address, "name": Self.handler,
        "unnamed": unnamed,
      ], contentWorld: .defaultClient)
  }

  public func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard let view, let box = message.body as? [Double] else {
      return pointed(message.body as? Int)
    }
    #if os(iOS)
      following = []
    #endif
    guard box.count == 4 else { return }
    let link = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
    #if os(macOS)
      view.scrollToVisible(link.insetBy(dx: 0, dy: -24))
    #else
      follow(link, in: view.scrollView)
    #endif
  }

  #if os(iOS)
    private func follow(_ link: CGRect, in page: UIScrollView) {
      var parent = view?.superview
      while let next = parent, !(next is UIScrollView) { parent = next.superview }
      guard let reader = parent as? UIScrollView else { return }
      let zoomed = link.applying(.init(scaleX: page.zoomScale, y: page.zoomScale))
      page.scrollRectToVisible(zoomed, animated: false)
      Self.reveal(zoomed, of: page, in: reader)
      let content = page.contentSize, room = page.bounds.size
      following = [
        // WebKit scrolls an enlarged page to the link by itself, some time after it has the focus.
        page.observe(\.contentOffset) { [weak self, weak reader] page, _ in
          MainActor.assumeIsolated {
            guard let reader, !page.isScrolledByHand, page.contentSize == content,
              page.bounds.size == room
            else {
              self?.following = []
              return
            }
            Self.reveal(zoomed, of: page, in: reader)
          }
        },
        reader.observe(\.contentOffset) { [weak self] reader, _ in
          MainActor.assumeIsolated { if reader.isScrolledByHand { self?.following = [] } }
        },
      ]
    }

    private static func reveal(_ link: CGRect, of page: UIScrollView, in reader: UIScrollView) {
      // Ends a scroll to where the link was.
      reader.setContentOffset(reader.contentOffset, animated: false)
      reader.scrollRectToVisible(
        reader.convert(link, from: page).insetBy(dx: 0, dy: -24), animated: true)
    }
  #endif
}

#if os(iOS)
  extension UIScrollView {
    fileprivate var isScrolledByHand: Bool { isDragging || isDecelerating || isZooming }
  }
#endif

extension EnvironmentValues {
  /// Takes the link that a person chooses in the message's document.
  @Entry public var linkChoice: LinkChoice?
  @Entry public var openLinkLabel = ""
  #if os(iOS)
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
  @ObservationIgnored weak var model: InboxModel?
  #if os(macOS)
    /// The window that the alert belongs to.
    @ObservationIgnored fileprivate weak var window: NSWindow?
  #endif
  @ObservationIgnored private(set) var choosing: Task<Void, Never>?
  @ObservationIgnored private var pointing: Task<Void, Never>?
  /// The link under the pointer, also before its destination is known.
  @ObservationIgnored private var hovered: Int?
  /// How often the message left the screen. A link chosen before must not open once it is back.
  private var departures = 0
  /// How long a chosen link may take, with every wait and check. It must not open later.
  @ObservationIgnored var patience = Duration.seconds(10)
  /// Where the link under the pointer leads.
  private(set) var pointed: String?
  /// The link that the alert asks about.
  private(set) var link: Link?
  var asks: Bool {
    get { link != nil }
    set { if !newValue { link = nil } }
  }
  /// Whether the reader still shows the document that the link belongs to.
  var isCurrent: Bool { link.map { shows($0.rich, of: $0.reader) } ?? false }

  // One reader can replace its document, when the images shown together leave more or less room.
  private func shows(_ rich: ReaderBody.Rich, of reader: MessageReader) -> Bool {
    guard let message, message.visible, !message.fallback else { return false }
    return message.presentation === reader && message.body?.rich?.matches(rich) == true
  }

  /// `images` are the remote images that the document shows.
  public func choose(
    _ index: Int, in rich: ReaderBody.Rich, displaying images: RemoteImageHost,
    with open: OpenURLAction
  ) {
    guard !asks, let reader = message?.presentation else { return }
    #if os(macOS)
      window = images.window
    #endif
    replaceChoice { deadline in
      var displayed = await self.result(by: deadline) { await images.displayed() }
      while let checked = displayed {
        guard
          let inspection = await self.inspect(index, in: rich, displaying: checked, by: deadline),
          !Task.isCancelled, self.shows(rich, of: reader)
        else { return }
        // An image that loads during the check takes its description out of the link's text.
        displayed = await self.result(by: deadline) { await images.displayed() }
        guard !Task.isCancelled, self.shows(rich, of: reader) else { return }
        guard displayed == checked else { continue }
        guard .now < deadline else { return }
        if !inspection.warnings.isEmpty {
          self.link = Link(index: index, rich: rich, reader: reader, inspection: inspection)
        } else if let url = URL(string: inspection.destination) {
          open(url)
        }
        return
      }
    }
  }

  /// What a link leads to, while this device may still show the message. A check outside a choice has
  /// its own `deadline`, just as far away.
  public func inspect(
    _ index: Int, in rich: ReaderBody.Rich, displaying images: Set<Int> = [],
    by deadline: ContinuousClock.Instant? = nil
  ) async -> LinkInspection? {
    guard let reader = message?.presentation else { return nil }
    let departure = departures
    let inspection = await result(by: deadline ?? .now + patience) {
      await self.check(index, in: rich, displaying: images, with: reader, since: departure)
    }
    return departures == departure && shows(rich, of: reader) ? inspection : nil
  }

  /// What `work` finds before the deadline. Some of its waits do not end when they are cancelled, so
  /// this leaves them behind.
  private func result<Value: Sendable>(
    by deadline: ContinuousClock.Instant, of work: @escaping @MainActor () async -> Value?
  ) async -> Value? {
    let (results, report) = AsyncStream.makeStream(of: Value?.self)
    let working = Task { report.yield(await work()) }
    let limit = Task {
      try? await Task.sleep(until: deadline)
      report.finish()
    }
    defer {
      working.cancel()
      limit.cancel()
    }
    for await result in results { return .now < deadline ? result : nil }
    return nil
  }

  private func check(
    _ index: Int, in rich: ReaderBody.Rich, displaying images: Set<Int>,
    with reader: MessageReader, since departure: Int
  ) async -> LinkInspection? {
    guard let message else { return nil }
    while !Task.isCancelled, departures == departure, shows(rich, of: reader) {
      let (readings, lapses) = (message.readings, message.lapses)
      do {
        return try await reader.inspectLink(at: index, in: rich, displaying: images)
      } catch MailboxFailure.conflict {
        // A commit overtook the check.
        try? await Task.sleep(for: .milliseconds(100))
      } catch MailboxFailure.invalidated {
        // After a mailbox change, the reader first follows the message to its new row. A mailbox
        // that went offline without a change brings no new reading to wait for.
        guard await model?.expectsReading(message) == true || message.readings != readings
        else { return nil }
        let followed = Observations { [weak self, weak message] in
          message?.readings != readings || message?.presentation !== reader
            || message?.lapses != lapses || self?.departures != departure
        }
        let waiting = Task { for await followed in followed where followed { break } }
        await withTaskCancellationHandler {
          await waiting.value
        } onCancel: {
          waiting.cancel()
        }
        // One that cannot follow gives up the choice.
        guard message.readings != readings else { return nil }
      } catch {
        return nil
      }
    }
    return nil
  }

  public func point(at index: Int?, in rich: ReaderBody.Rich) {
    pointing?.cancel()
    hovered = index
    if pointed != nil { pointed = nil }
    guard let index else { return }
    // The web view can still hold the links from before a read that changed only where they lead.
    let current = message?.body?.rich
    let rich = current?.document == rich.document ? current ?? rich : rich
    pointing = Task {
      let destination = await inspect(index, in: rich)?.destination
      if !Task.isCancelled { pointed = destination }
    }
  }

  /// Call before the reader changes. The pointer can stay over a link of the same document.
  func replace(_ rich: ReaderBody.Rich, with next: ReaderBody.Rich?) {
    guard next?.matches(rich) != true else { return }
    let kept = next?.document == rich.document ? hovered : nil
    point(at: nil, in: rich)
    hovered = kept
  }

  /// Names the destination again once another reader shows the message.
  func pointAgain() {
    guard pointed == nil, let hovered, let rich = message?.body?.rich else { return }
    point(at: hovered, in: rich)
  }

  func clear() {
    departures += 1
    choosing?.cancel()
    pointing?.cancel()
    hovered = nil
    pointed = nil
    link = nil
  }

  public func copy(_ index: Int, in rich: ReaderBody.Rich) {
    act(on: index, in: rich) {
      #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString($0, forType: .string)
      #else
        UIPasteboard.general.string = $0
      #endif
    }
  }

  func proceed(to index: Int, in rich: ReaderBody.Rich, with open: OpenURLAction) {
    act(on: index, in: rich) { if let url = URL(string: $0) { open(url) } }
  }

  /// Checks the link again first.
  private func act(
    on index: Int, in rich: ReaderBody.Rich, _ action: @escaping @MainActor (String) -> Void
  ) {
    replaceChoice { deadline in
      guard let destination = await self.inspect(index, in: rich, by: deadline)?.destination,
        !Task.isCancelled, .now < deadline
      else { return }
      action(destination)
    }
  }

  private func replaceChoice(
    with work: @escaping @MainActor (_ deadline: ContinuousClock.Instant) async -> Void
  ) {
    model?.choosingLink?.cancel()
    let deadline = ContinuousClock.now + patience
    choosing = Task { await work(deadline) }
    model?.choosingLink = choosing
  }
}

#if os(iOS)
  /// Shows where the link under the pointer leads, as the Mac's help tag does. iPadOS has none.
  private struct PointerTag: ViewModifier {
    let choice: LinkChoice
    let colors: MailColors
    @State private var pointer: CGPoint?
    @State private var place: CGPoint?

    func body(content: Content) -> some View {
      content
        // A touch also points at a link in the document, but it does not hover.
        .onContinuousHover {
          guard case .active(let point) = $0 else { return pointer = nil }
          // A touch or a click can leave the link pointed at before the pointer comes back to it.
          if pointer == nil { place = point }
          pointer = point
        }
        .onChange(of: choice.pointed) { place = pointer }
        .overlay(alignment: .topLeading) {
          GeometryReader { space in
            if let destination = choice.pointed, pointer != nil, let place,
              let bounds = space.bounds(of: .scrollView(axis: .vertical))
            {
              let width = space.size.width
              // The window's search bar and New Message float over the end of the reader.
              let screen = bounds.divided(atDistance: 60, from: .maxYEdge).remainder
              Text(verbatim: destination)
                .font(.caption2).foregroundStyle(colors.primary)
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(
                  colors.panel.shadow(.drop(color: colors.helpTagShadow, radius: 3, y: 2)),
                  in: .rect(cornerRadius: 6)
                )
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(colors.separator) }
                .visualEffect { tag, proxy in
                  let size = proxy.size
                  // In the lower half it goes above.
                  let y = place.y > screen.midY ? place.y - size.height - 8 : place.y + 18
                  return tag.offset(
                    x: max(0, min(place.x, width - size.width)),
                    y: max(screen.minY, min(y, screen.maxY - size.height)))
                }
                // Room to show it whole, also over a short message. One too long for the screen
                // ends in an ellipsis.
                .frame(width: min(width, 400), height: screen.height, alignment: .topLeading)
                .transition(.opacity.animation(.easeOut(duration: 0.15)))
            }
          }
          .allowsHitTesting(false)
        }
        // The Thread's next message would cover it.
        .zIndex(choice.pointed == nil ? 0 : 1)
    }
  }
#endif

/// Shows a link's whole destination before it opens: in a help tag at the pointer, and with what
/// is wrong with it in an alert.
struct LinkDetails: ViewModifier {
  @Bindable var choice: LinkChoice
  let catalog: InterfaceCatalog
  @Environment(\.openURL) private var openURL
  @Environment(\.colorScheme) private var scheme
  private var colors: MailColors { MailColors(scheme: scheme) }
  #if os(macOS)
    @State private var escape: Any?
  #endif

  func body(content: Content) -> some View {
    content
      #if os(macOS)
        .help(choice.pointed ?? "")
        // As the default action Cancel answers only Return, which leaves Escape without a button.
        .onChange(of: choice.asks) {
          stopEscape()
          guard choice.asks else { return }
          escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            guard $0.keyCode == 53, let window = choice.window, $0.window?.sheetParent === window
            else { return $0 }
            choice.asks = false
            return nil
          }
        }
        .onDisappear(perform: stopEscape)
      #else
        .modifier(PointerTag(choice: choice, colors: colors))
      #endif
      // Another message, Drafts or the Outbox can take the reader's place.
      .onDisappear(perform: choice.clear)
      // Behind the message, so that the alert's tint does not reach its content.
      .background {
        #if os(macOS)
          alert.dialogIcon(icon)
        #else
          alert.tint(colors.ink)
        #endif
      }
      .onChange(of: choice.isCurrent) { if !$1 { choice.asks = false } }
  }

  private var alert: some View {
    Color.clear.alert(
      catalog.text("messageBody.cautionTitle"), isPresented: $choice.asks, presenting: choice.link
    ) { link in
      Button(catalog.text("common.cancel"), role: .cancel) {}
        // iPhone and iPad would fill a default action in system blue.
        #if os(macOS)
          .keyboardShortcut(.defaultAction)
        #endif
      // The Mac puts the red action last. iPhone and iPad put it first, and Cancel last by itself.
      #if os(macOS)
        copy(link)
        proceed(to: link)
      #else
        proceed(to: link)
        copy(link)
      #endif
    } message: {
      Text(verbatim: message($0.inspection))
    }
  }

  #if os(macOS)
    private func stopEscape() {
      if let escape { NSEvent.removeMonitor(escape) }
      escape = nil
    }

    /// The shield in its 56pt tile. An alert enlarges a plain symbol, draws it in gray, and gives
    /// any image 64pt.
    private var icon: Image {
      let symbol = NSImage(
        systemSymbolName: "exclamationmark.shield", accessibilityDescription: nil)?
        .withSymbolConfiguration(
          .init(pointSize: 22, weight: .regular)
            .applying(.init(paletteColors: [NSColor(colors.warning)])))
      let tile = NSColor(colors.quiet)
      return Image(
        nsImage: NSImage(size: CGSize(width: 64, height: 64), flipped: false) { bounds in
          let box = bounds.insetBy(dx: 4, dy: 4)
          tile.setFill()
          NSBezierPath(roundedRect: box, xRadius: 14, yRadius: 14).fill()
          if let size = symbol?.size {
            symbol?.draw(
              in: CGRect(
                x: box.midX - size.width / 2, y: box.midY - size.height / 2,
                width: size.width, height: size.height))
          }
          return true
        })
    }
  #endif

  private func copy(_ link: LinkChoice.Link) -> some View {
    Button(catalog.text("messageBody.copyLink")) { choice.copy(link.index, in: link.rich) }
  }

  private func proceed(to link: LinkChoice.Link) -> some View {
    Button(catalog.text("messageBody.proceed"), role: .destructive) {
      choice.proceed(to: link.index, in: link.rich, with: openURL)
    }
  }

  private func message(_ link: LinkInspection) -> String {
    let warnings = LinkInspection.Warning.allCases.filter(link.warnings.contains).map {
      catalog.text(
        "messageBody.warning", values: ["warning": catalog.text("linkWarnings.\($0.rawValue)")])
    }
    return catalog.text(
      "messageBody.cautionMessage",
      values: ["warnings": warnings.joined(separator: "\n"), "destination": link.destination])
  }
}
