import Foundation
import MailDomain
import MailEngine
import Observation
import SwiftUI
import WebKit

/// The device's saved choice for remote images. The Expo client wrote the same local value,
/// so a saved Never, or a mailbox's own choice, still applies after the upgrade.
@Observable public final class RemoteContentSettings {
  public typealias Policy = MessageReader.Policy

  private struct Saved: Codable {
    var policy = Policy.ask
    var overrides: [String: Policy] = [:]
  }

  public static let shared = RemoteContentSettings()
  private static let key = "dev.unwired.remote-content-settings"
  private let defaults: UserDefaults
  private var saved: Saved
  // Never ends the permission given to open messages, even if Ask returns at once.
  private(set) var withdrawals = 0

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    // Missing or unreadable settings ask, which loads nothing without consent.
    saved =
      defaults.string(forKey: Self.key).flatMap {
        try? JSONDecoder().decode(Saved.self, from: Data($0.utf8))
      } ?? Saved()
  }

  public var policy: Policy { saved.policy }

  func policy(for connection: MailboxScope.Connection.ID) -> Policy {
    saved.overrides[connection.rawValue] ?? saved.policy
  }

  public func choose(_ policy: Policy) {
    var next = saved
    next.policy = policy
    guard let data = try? JSONEncoder().encode(next) else { return }
    defaults.set(String(decoding: data, as: UTF8.self), forKey: Self.key)
    if policy == .never { withdrawals += 1 }
    saved = next
  }
}

/// What the open message may load now.
public struct RemoteImageAccess: Equatable {
  let reader: MessageReader
  let policy: MessageReader.Policy
  let consent: Bool
  // Never followed by the same choice is still new access.
  let withdrawals: Int
  // The same reader again, at a later mailbox revision.
  var readings = 0
  // A window in the background can hold access that Settings has since withdrawn.
  var current: @MainActor @Sendable () -> Bool = { true }
  var authorized: Bool { policy == .always || (policy == .ask && consent) }

  public static func == (a: Self, b: Self) -> Bool {
    a.reader === b.reader && a.policy == b.policy && a.consent == b.consent
      && a.withdrawals == b.withdrawals && a.readings == b.readings
  }
}

extension EnvironmentValues {
  @Entry public var remoteImageAccess: RemoteImageAccess?
  @Entry public var remoteImageLabel = ""
}

/// Shows authorized images in one web view. Page scripts stay off. Only WebKit's isolated
/// world reports which placeholders are near and swaps in validated local data.
public final class RemoteImageHost: NSObject, WKScriptMessageHandler {
  private static let handler = "nearbyImages"
  private weak var view: WKWebView?
  #if os(macOS)
    var window: NSWindow? { view?.window }
  #endif
  private var access: RemoteImageAccess?
  private var near: Set<Int> = []
  private var visible: ClosedRange<CGFloat> = 0...0
  private var shown: Set<Int> = []
  private var tried: Set<String> = []
  private var loads: [String: Task<Void, Never>] = [:]
  private var revision = 0
  private var syncing: Task<Void, Never>?

  public func attach(to view: WKWebView) {
    self.view = view
    view.configuration.userContentController.add(
      self, contentWorld: .defaultClient, name: Self.handler)
  }

  /// Call once the document has loaded. The label names images without a description.
  public func observe(label: String) async {
    #if os(iOS)
      let symbol = UIImage(
        systemName: "photo", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18))
      let icon = symbol?.pngData()?.base64EncodedString() ?? ""
    #else
      // The page scales it down, so it stays sharp on a Retina display.
      let symbol = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 54, weight: .regular))
      let icon =
        symbol?.tiffRepresentation.flatMap(NSBitmapImageRep.init)?
        .representation(using: .png, properties: [:])?.base64EncodedString() ?? ""
    #endif
    _ = try? await view?.callAsyncJavaScript(
      """
      const slots = [...document.querySelectorAll('[data-remote]')];
      let reported = '';
      globalThis.remoteImages = new Map();
      globalThis.remoteWithdrawals = 0;
      // The document takes its whole height, so only the reader knows which part is on the screen.
      globalThis.reportNear = () => {
        if (!globalThis.visibleRange) return;
        // The reader reports each quarter of a page, so the margin stays within one screen meanwhile.
        // A pinch enlarges the page inside the web view. Each box already leaves out how far that
        // page has scrolled.
        const { scale, width } = visualViewport;
        const [top, bottom] = visibleRange.map((edge) => edge / scale);
        const margin = (bottom - top) * 3 / 4;
        const near = [...document.querySelectorAll('[data-remote]')].filter((slot) => {
          const box = slot.getBoundingClientRect();
          return margin > 0 && box.bottom > top - margin && box.top < bottom + margin &&
            box.right >= 0 && box.left <= width;
        }).map((slot) => Number(slot.dataset.remote));
        if (near.join() === reported) return;
        reported = near.join();
        webkit.messageHandlers[name].postMessage(near);
      };
      // A wide message scrolls sideways by itself.
      visualViewport.onresize = visualViewport.onscroll = document.onscroll = () => reportNear();
      const root = document.documentElement.style;
      root.setProperty('--image-label', JSON.stringify(label));
      root.setProperty('--image-icon', 'url(data:image/png;base64,' + icon + ')');
      let sized;
      globalThis.sizeSlots = () => slots.forEach((slot) => {
        if (!slot.isConnected) return;
        // The declared size is a minimum, so a long description or larger text still fits.
        const { width, height } = slot.dataset;
        const isShare = width?.endsWith('%');
        const least = width ? 'min(100%, ' + width + (isShare ? ')' : 'px)') : '';
        // The width of the sender's box around the slot, with or without the slot's label.
        const box = (labelled) => {
          slot.toggleAttribute('data-small', !labelled);
          slot.style.minWidth = '100%';
          const width = slot.offsetWidth;
          slot.style.minWidth = least;
          return width;
        };
        if (height) slot.style.minHeight = Math.min(height, 2000) + 'px';
        // Without its label and padding, a slot shows how much room its image has.
        slot.style.paddingInline = '0';
        slot.toggleAttribute('data-large', false);
        const around = box(false);
        let room = width ? slot.offsetWidth : around;
        if (width < 120) {
          room = width;
        } else if (room < 120 && (!isShare || around < 12) && box(true) > around) {
          // A table cell can still grow with the label. Any other box is as narrow as it looks. A
          // share of the cell stays a share, unless the cell holds nothing else.
          room = 120;
        }
        const small = room < 120 || height < 48;
        // A divider stays as thin as its image. A share is measured in whole pixels.
        slot.style.paddingInline = room <= 12 ? '0' : '';
        slot.style.paddingBlock = height < 4 ? '0' : '';
        slot.toggleAttribute('data-small', small);
        slot.toggleAttribute('data-large', Boolean(height) && !small);
      });
      const resized = () => {
        if (sized === innerWidth) return;
        sized = innerWidth;
        sizeSlots();
        globalThis.arrange?.();
      };
      addEventListener('resize', resized);
      resized();
      """, arguments: ["name": Self.handler, "label": label, "icon": icon],
      contentWorld: .defaultClient)
    await reportNear()
  }

  /// Follows the part of the document on the screen. Images load there and up to one screen around it.
  public func move(to visible: ClosedRange<CGFloat>) {
    self.visible = visible
    Task { await reportNear() }
  }

  private func reportNear() async {
    _ = try? await view?.callAsyncJavaScript(
      "globalThis.visibleRange = range; globalThis.reportNear?.();",
      arguments: ["range": [visible.lowerBound, visible.upperBound]], contentWorld: .defaultClient)
  }

  public func update(_ access: RemoteImageAccess?) {
    guard self.access != access else { return }
    self.access = access
    refresh()
  }

  public func stop() {
    view?.configuration.userContentController.removeScriptMessageHandler(
      forName: Self.handler, contentWorld: .defaultClient)
    view = nil
    access = nil
    syncing?.cancel()
    for load in loads.values { load.cancel() }
  }

  public func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard let indexes = message.body as? [Int] else { return }
    near = Set(indexes)
    refresh()
  }

  // Policy, consent and the visible range reach the reader in order, before any request.
  private func refresh() {
    revision += 1
    guard syncing == nil else { return }
    syncing = Task {
      defer { syncing = nil }
      while let access, !Task.isCancelled {
        let current = revision
        await access.reader.configure(device: access.authorized ? access.policy : nil)
        if access.consent { await access.reader.loadImages() }
        await access.reader.visibleImages(near)
        if current != revision { continue }
        tried.removeAll()
        if access.authorized { load() } else { await hide() }
        if current == revision { return }
      }
    }
  }

  private func load() {
    guard let access, access.authorized, access.current(),
      let urls = access.reader.body.rich?.remoteImages
    else {
      return
    }
    let wanted = near.subtracting(shown).filter(urls.indices.contains).sorted()
    for index in wanted {
      let url = urls[index]
      guard loads.count < 6, loads[url] == nil, tried.insert(url).inserted else { continue }
      loads[url] = Task {
        for index in wanted where urls[index] == url {
          guard access.current(),
            let image = try? await access.reader.remoteImage(at: index, while: access.current)
          else { break }
          await show(image.source, at: index, for: access)
        }
        loads[url] = nil
        if view != nil { load() }
      }
    }
  }

  /// The images that took their placeholders' places, or nil when the page cannot say. An image
  /// can still be decoding, or fail to.
  func displayed() async -> Set<Int>? {
    let indexes = try? await view?.callAsyncJavaScript(
      "return [...(globalThis.remoteImages ?? new Map()).keys()].map((i) => Number(i.dataset.remote))",
      contentWorld: .defaultClient)
    return (indexes as? [Int]).map(Set.init)
  }

  private func show(_ source: String, at index: Int, for access: RemoteImageAccess) async {
    guard self.access == access, access.current() else { return }
    shown.insert(index)
    _ = try? await view?.callAsyncJavaScript(
      """
      const slot = document.querySelector('[data-remote="' + index + '"]');
      if (!slot || slot.localName === 'img') return;
      const withdrawals = remoteWithdrawals;
      const image = document.createElement('img');
      image.alt = slot.textContent;
      image.dataset.remote = index;
      image.className = slot.dataset.class ?? '';
      image.style.cssText = slot.dataset.style ?? '';
      image.style.maxWidth ||= '100%';
      image.src = source;
      await image.decode();
      // The image takes the placeholder's place, so it inherits what its sender's boxes set.
      const replace = () => {
        if (withdrawals !== remoteWithdrawals || !slot.isConnected) return;
        remoteImages.set(image, slot);
        slot.replaceWith(image);
        return image;
      };
      if (globalThis.arrange) await arrange(slot, replace); else replace();
      reportNear();
      """, arguments: ["source": source, "index": index], contentWorld: .defaultClient)
    if self.access?.authorized != true { await hide() }
  }

  private func hide() async {
    shown.removeAll()
    _ = try? await view?.callAsyncJavaScript(
      """
      globalThis.remoteWithdrawals += 1;
      for (const [image, slot] of globalThis.remoteImages ?? []) image.replaceWith(slot);
      if (globalThis.remoteImages?.size) {
        remoteImages.clear();
        sizeSlots();
      }
      globalThis.arrange?.();
      """, contentWorld: .defaultClient)
  }
}
