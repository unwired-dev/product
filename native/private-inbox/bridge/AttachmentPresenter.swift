import Foundation

// The system Attachment Preview, share sheet and, for saving, the Save to Files picker on iPhone and
// iPad or the save panel on the Mac, for one Downloaded Attachment. Quick Look shows a file without
// launching another app or running it; sharing hands only this file to the chosen service; saving
// writes a copy where the person chooses. `ended` runs once when the system no longer needs the
// file, so its owner can defer deleting it until then, with the saved copy's location after a
// save. On the Mac a copy that could not be written ends with `failed` and the chosen folder
// instead.

// The window whose reader asked for the presentation, captured when the request arrives so a
// later focus change cannot move the preview or share sheet into another window.
#if os(iOS)
  import UIKit
  typealias PresentationWindow = UIWindow
#elseif os(macOS)
  import AppKit
  typealias PresentationWindow = NSWindow
#endif
@MainActor final class PresentationOrigin {
  weak var window: PresentationWindow?
  init(_ window: PresentationWindow?) { self.window = window }
}

#if os(iOS)
  import QuickLook
  import UIKit

  @MainActor enum AttachmentPresenter {
    enum Action: String {
      case open, share, save
      var saves: Bool { self == .save }
    }

    static func origin() -> PresentationOrigin {
      let scene = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }
      return PresentationOrigin(scene?.keyWindow)
    }

    static func present(
      _ url: URL, action: Action, from origin: PresentationOrigin,
      failed: @escaping @MainActor (URL) -> Void,
      ended: @escaping @MainActor (URL?) -> Void
    ) -> Bool {
      guard let window = origin.window, !window.isHidden,
        window.windowScene?.activationState == .foregroundActive,
        let presenter = topController(in: window), !presenter.isBeingPresented,
        !presenter.isBeingDismissed, presenter.viewIfLoaded?.window === window
      else { return false }
      switch action {
      case .share:
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, _, _, _ in
          MainActor.assumeIsolated { ended(nil) }
        }
        // iPad shows the sheet as a popover from the reader.
        if let popover = sheet.popoverPresentationController {
          popover.sourceView = presenter.view
          popover.sourceRect = CGRect(
            x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
          popover.permittedArrowDirections = []
        }
        presenter.present(sheet, animated: true)
      case .save:
        // The system picker saves a copy where the person chooses, handling a name already there.
        let picker = AttachmentSavePicker(forExporting: [url], asCopy: true)
        let next = SaveDestination(ended: ended)
        picker.destination = next
        picker.delegate = next
        presenter.present(picker, animated: true)
      case .open:
        let preview = AttachmentPreviewController()
        let next = PreviewSource(url: url) { ended(nil) }
        preview.source = next
        preview.dataSource = next
        preview.delegate = next
        presenter.present(preview, animated: true)
      }
      return true
    }

    private static func topController(in window: UIWindow?) -> UIViewController? {
      var controller = window?.rootViewController
      while let presented = controller?.presentedViewController { controller = presented }
      return controller
    }
  }

  // Each presented controller retains its own weak data source/delegate, including stacked previews.
  @MainActor final class AttachmentPreviewController: QLPreviewController {
    var source: PreviewSource?
  }

  @MainActor final class AttachmentSavePicker: UIDocumentPickerViewController {
    var destination: SaveDestination?
  }

  // Ends with the saved copy's location, or nil when the person cancelled.
  @MainActor final class SaveDestination: NSObject, UIDocumentPickerDelegate {
    private var ended: (@MainActor (URL?) -> Void)?
    init(ended: @escaping @MainActor (URL?) -> Void) { self.ended = ended }
    private func end(_ saved: URL?) {
      let ended = self.ended
      self.ended = nil
      ended?(saved)
    }
    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) { end(urls.first) }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { end(nil) }
  }

  @MainActor
  final class PreviewSource: NSObject, QLPreviewControllerDataSource,
    @preconcurrency QLPreviewControllerDelegate
  {
    let url: URL
    private var ended: (@MainActor () -> Void)?
    init(url: URL, ended: @escaping @MainActor () -> Void) {
      self.url = url
      self.ended = ended
    }
    func end() {
      let ended = self.ended
      self.ended = nil
      ended?()
    }
    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
    func previewController(_ controller: QLPreviewController, previewItemAt index: Int)
      -> any QLPreviewItem
    { url as NSURL }
    func previewControllerDidDismiss(_ controller: QLPreviewController) { end() }
  }
#elseif os(macOS)
  import AppKit
  import Quartz

  @MainActor enum AttachmentPresenter {
    // Besides the save panel, a copy can go straight to Downloads: refusing a name already there,
    // keeping both under a free name, or replacing the file.
    enum Action: String {
      case open, share, save, downloads, downloadsKeepBoth, downloadsReplace
      var saves: Bool { self != .open && self != .share }
    }

    // `nextResponder` does not retain, so each window's controller is owned here until the window
    // closes, when the window's original responder chain is restored.
    private static var controllers: [ObjectIdentifier: PreviewController] = [:]
    // The picker and the chosen service keep their delegates weakly.
    private static var shares: Set<ShareLease> = []

    private static func controller(for window: NSWindow) -> PreviewController {
      let key = ObjectIdentifier(window)
      if let current = controllers[key] { return current }
      let controller = PreviewController()
      controller.nextResponder = window.nextResponder
      window.nextResponder = controller
      controllers[key] = controller
      controller.closing = NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification, object: window, queue: .main
      ) { [weak window] _ in
        MainActor.assumeIsolated {
          guard let window, let owned = controllers.removeValue(forKey: key) else { return }
          if window.nextResponder === owned { window.nextResponder = owned.nextResponder }
          // The panel's data source does not retain the controller either.
          if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
            (panel.dataSource as AnyObject?) === owned
          {
            panel.dataSource = nil
            panel.orderOut(nil)
          }
          owned.show(nil, ended: nil)
          if let closing = owned.closing { NotificationCenter.default.removeObserver(closing) }
        }
      }
      return controller
    }

    static func origin() -> PresentationOrigin {
      PresentationOrigin(NSApp.keyWindow ?? NSApp.mainWindow)
    }

    static func present(
      _ url: URL, action: Action, from origin: PresentationOrigin,
      failed: @escaping @MainActor (URL) -> Void,
      ended: @escaping @MainActor (URL?) -> Void
    ) -> Bool {
      guard let window = origin.window, window.isVisible, let view = window.contentView
      else { return false }
      if action == .save {
        return save(url, on: window, failed: failed, ended: ended)
      }
      if action == .share {
        let picker = NSSharingServicePicker(items: [url])
        let lease = ShareLease { lease in
          shares.remove(lease)
          ended(nil)
        }
        shares.insert(lease)
        picker.delegate = lease
        picker.show(
          relativeTo: NSRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1),
          of: view, preferredEdge: .minY)
        return true
      }
      guard let panel = QLPreviewPanel.shared() else { return false }
      // The shared panel negotiates through the active window's responder chain.
      window.makeKeyAndOrderFront(nil)
      window.makeMain()
      let preview = controller(for: window)
      preview.show(url, ended: nil)
      // A hidden panel adopts no controller, so it is shown before the check.
      let wasVisible = panel.isVisible
      panel.makeKeyAndOrderFront(nil)
      panel.updateController()
      guard (panel.currentController as AnyObject?) === preview else {
        if !wasVisible { panel.orderOut(nil) }
        preview.show(nil, ended: nil)
        return false
      }
      preview.show(url) { ended(nil) }
      panel.reloadData()
      return true
    }
  }

  extension AttachmentPresenter {
    enum DownloadsSave { case saved(URL), exists, failed }

    // The person's Downloads folder, which the sandbox reaches through a link in the container.
    nonisolated static var downloads: URL? {
      FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?
        .resolvingSymlinksInPath()
    }

    // Writes a copy into Downloads under the attachment's name, off the main thread. A name already
    // there is refused, kept beside as Finder numbers it (“name 2.pdf”), or replaced, by `action`.
    // The copy is written to a hidden file of its own first and then renamed into place, so a
    // failed write never leaves a partial file or removes one another save wrote.
    static func saveToDownloads(_ url: URL, _ action: Action) async -> DownloadsSave {
      await Task.detached(priority: .userInitiated) {
        guard let folder = downloads else { return .failed }
        let staged = folder.appendingPathComponent(".\(UUID().uuidString).download")
        defer { try? FileManager.default.removeItem(at: staged) }
        do {
          try Data(contentsOf: url, options: .alwaysMapped)
            .write(to: staged, options: .withoutOverwriting)
        } catch {
          return .failed
        }
        let name = url.lastPathComponent
        if action == .downloadsReplace {
          let destination = folder.appendingPathComponent(name)
          return rename(staged.path, destination.path) == 0 ? .saved(destination) : .failed
        }
        let stem = (name as NSString).deletingPathExtension
        let suffix = (name as NSString).pathExtension
        for number in (action == .downloads ? 1 : 2)... {
          let numbered = number == 1 ? name : "\(stem) \(number)"
          let destination = folder.appendingPathComponent(
            number == 1 || suffix.isEmpty ? numbered : "\(numbered).\(suffix)")
          if renamex_np(staged.path, destination.path, UInt32(RENAME_EXCL)) == 0 {
            return .saved(destination)
          }
          guard errno == EEXIST else { return .failed }
          if action == .downloads { return .exists }
        }
        return .failed
      }.value
    }

    // The save panel, as a sheet on the reader's window, names the copy after the attachment and
    // confirms replacing a file already there; the copy is then written off the main thread.
    fileprivate static func save(
      _ url: URL, on window: NSWindow, failed: @escaping @MainActor (URL) -> Void,
      ended: @escaping @MainActor (URL?) -> Void
    ) -> Bool {
      guard window.attachedSheet == nil else { return false }
      let panel = NSSavePanel()
      panel.nameFieldStringValue = url.lastPathComponent
      panel.isExtensionHidden = false
      panel.beginSheetModal(for: window) { response in
        MainActor.assumeIsolated {
          guard response == .OK, let destination = panel.url else { return ended(nil) }
          Task {
            do {
              // The panel's grant to write there ends with the write; Finder still reveals it.
              defer { destination.stopAccessingSecurityScopedResource() }
              try await Task.detached(priority: .userInitiated) {
                try Data(contentsOf: url, options: .alwaysMapped)
                  .write(to: destination, options: .atomic)
              }.value
              ended(destination)
            } catch {
              failed(destination.deletingLastPathComponent())
            }
          }
        }
      }
      return true
    }
  }

  // Ends when the person dismisses the picker, or when the chosen service finishes or fails.
  final class ShareLease: NSObject, NSSharingServicePickerDelegate, NSSharingServiceDelegate {
    private var ended: (@MainActor (ShareLease) -> Void)?
    init(ended: @escaping @MainActor (ShareLease) -> Void) { self.ended = ended }

    @MainActor private func end() {
      let ended = self.ended
      self.ended = nil
      ended?(self)
    }
    func sharingServicePicker(
      _ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?
    ) {
      MainActor.assumeIsolated {
        if let service { service.delegate = self } else { end() }
      }
    }
    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
      MainActor.assumeIsolated { end() }
    }
    func sharingService(
      _ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error
    ) {
      MainActor.assumeIsolated { end() }
    }
  }

  final class PreviewController: NSResponder, QLPreviewPanelDataSource {
    private(set) var url: URL?
    private var ended: (@MainActor () -> Void)?
    var closing: (any NSObjectProtocol)?

    // Showing another file, or nothing, ends the previous preview's lease.
    @MainActor func show(_ next: URL?, ended nextEnded: (@MainActor () -> Void)?) {
      let previous = ended
      url = next
      ended = nextEnded
      previous?()
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { url != nil }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = self }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
      panel.dataSource = nil
      MainActor.assumeIsolated { show(nil, ended: nil) }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { url == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
      url.map { $0 as NSURL }
    }
  }
#endif
