import Foundation
import ImageIO
import UniformTypeIdentifiers

// The system's own ways to choose files for a Draft. Each resolves `[{ uri, name, type }]`, or
// `{ name, type, oversized: "true" }` without a uri for an oversized representation, or an empty
// list when the person chooses nothing. iPhone and iPad copy admitted files into a
// temporary folder that import or the next launch removes; a Mac file stays where it is and is
// read through the open panel's grant.
// One pick adds at most this many files, as TypeScript's `pickLimit`, so a huge selection is
// never copied or listed.
private let pickLimit = 20

// A file over the per-file limit is listed, so the composer can say it is too large, but it is
// never copied into app-owned staging. The system may already have made a temporary copy.
private func isOversized(_ url: URL) -> Bool {
  (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }
    .map { $0 > PrivateInboxStore.draftAssetLimit } ?? false
}

private func oversizedFile(_ url: URL, name: String, type: UTType? = nil) -> [String: String] {
  var file = pickedFile(url, name: name, type: type)
  file["uri"] = nil
  file["oversized"] = "true"
  return file
}

// Concrete source types win. Filesystem metadata and names can leave extensionless images unknown,
// so inspect only a bounded header with ImageIO, without decoding or loading a complete image.
private func pickedType(_ url: URL, declared: UTType?) -> String {
  if let type = declared?.preferredMIMEType { return type }
  let scoped = url.startAccessingSecurityScopedResource()
  defer { if scoped { url.stopAccessingSecurityScopedResource() } }
  let values = try? url.resourceValues(forKeys: [.contentTypeKey, .isRegularFileKey])
  if let type = values?.contentType?.preferredMIMEType
    ?? UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
  {
    return type
  }
  guard values?.isRegularFile == true, let file = try? FileHandle(forReadingFrom: url) else {
    return ""
  }
  defer { try? file.close() }
  guard
    let bytes = try? file.read(upToCount: 4_096),
    let source = CGImageSourceCreateWithData(bytes as CFData, nil),
    let identifier = CGImageSourceGetType(source)
  else { return "" }
  return UTType(identifier as String)?.preferredMIMEType ?? ""
}

private func pickedFile(_ url: URL, name: String? = nil, type declared: UTType? = nil)
  -> [String: String]
{
  return [
    "uri": url.absoluteString, "name": name ?? url.lastPathComponent,
    "type": pickedType(url, declared: declared),
  ]
}

#if os(iOS)
  import PhotosUI
  import UIKit

  @MainActor enum DraftFilePicker {
    private static var active: (any NSObjectProtocol)?

    static func pick(_ source: String) async throws -> [[String: String]] {
      switch source {
      case "paste": return try await pasted()
      case "photos", "files": break
      default: throw RegistrationError.unavailable
      }
      guard
        active == nil,
        let presenter = topController(),
        !presenter.isBeingPresented, !presenter.isBeingDismissed
      else { throw RegistrationError.unavailable }
      return try await withCheckedThrowingContinuation { continuation in
        let finish: @MainActor (Result<[[String: String]], any Error>) -> Void = { result in
          active = nil
          continuation.resume(with: result)
        }
        if source == "photos" {
          var configuration = PHPickerConfiguration()
          configuration.filter = .images
          configuration.selectionLimit = pickLimit
          let picker = PHPickerViewController(configuration: configuration)
          let delegate = PhotoDelegate(finish: finish)
          picker.delegate = delegate
          active = delegate
          presenter.present(picker, animated: true)
        } else {
          let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
          picker.allowsMultipleSelection = true
          let delegate = DocumentDelegate(finish: finish)
          picker.delegate = delegate
          active = delegate
          presenter.present(picker, animated: true)
        }
      }
    }

    // A folder of its own per file, so names never collide.
    nonisolated static func destination(_ name: String) throws -> URL {
      let folder = RegistrationStore.pickedDraftFiles.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.complete])
      let safe = PrivateInboxStore.attachmentName(name)
      return folder.appendingPathComponent(safe)
    }

    // A moved or copied file keeps its own protection class, so each staged plaintext copy is set
    // to complete protection explicitly and stays unreadable while the device is locked.
    nonisolated static func protect(_ file: URL) throws {
      try FileManager.default.setAttributes(
        [.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
    }

    // Images on the pasteboard, copied as files. Item providers load lazily, so only the first
    // `pickLimit` images are ever decoded or copied, however many the pasteboard holds.
    private static func pasted() async throws -> [[String: String]] {
      let providers = UIPasteboard.general.itemProviders.lazy
        .filter { $0.registeredContentTypes.contains { $0.conforms(to: .image) } }
        .prefix(pickLimit)
      var files: [[String: String]] = []
      do {
        for provider in providers {
          files.append(try await PhotoDelegate.copy(provider))
        }
        return files
      } catch {
        for file in files {
          if let uri = file["uri"], let url = URL(string: uri) {
            RegistrationStore.discardPickedDraftFile(url)
          }
        }
        throw error
      }
    }

    private static func topController() -> UIViewController? {
      var controller = AttachmentPresenter.origin().window?.rootViewController
      while let presented = controller?.presentedViewController { controller = presented }
      return controller
    }
  }

  private final class PhotoDelegate: NSObject, PHPickerViewControllerDelegate {
    let finish: @MainActor (Result<[[String: String]], any Error>) -> Void
    // The pick's first callback answers it; a later one would copy the selection again.
    private var answered = false
    init(finish: @escaping @MainActor (Result<[[String: String]], any Error>) -> Void) {
      self.finish = finish
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
      picker.dismiss(animated: true)
      guard !answered else { return }
      answered = true
      let finish = self.finish
      Task { @MainActor in
        var files: [[String: String]] = []
        do {
          for result in results {
            files.append(try await Self.copy(result.itemProvider))
          }
          finish(.success(files))
        } catch {
          // Copies from earlier selections in a failed batch are no longer needed.
          for file in files {
            if let uri = file["uri"], let url = URL(string: uri) {
              RegistrationStore.discardPickedDraftFile(url)
            }
          }
          finish(.failure(error))
        }
      }
    }

    // The provider's file exists only during its callback, so it is copied there.
    static func copy(_ provider: NSItemProvider) async throws -> [String: String] {
      let type =
        provider.registeredContentTypes.first { $0.conforms(to: .image) } ?? UTType.image
      return try await withCheckedThrowingContinuation { continuation in
        _ = provider.loadFileRepresentation(for: type, openInPlace: false) { url, _, error in
          do {
            guard let url else { throw error ?? RegistrationError.unavailable }
            // A generic image type has no MIME type; retain the source file's type before renaming.
            let declared =
              type.preferredMIMEType == nil ? UTType(filenameExtension: url.pathExtension) : type
            // A name without an extension takes the provided image type's usual one.
            let fileExtension =
              url.pathExtension.isEmpty ? type.preferredFilenameExtension ?? "" : url.pathExtension
            let base = provider.suggestedName ?? url.lastPathComponent
            let name =
              fileExtension.isEmpty || !URL(fileURLWithPath: base).pathExtension.isEmpty
              ? base : "\(base).\(fileExtension)"
            guard !isOversized(url) else {
              continuation.resume(returning: oversizedFile(url, name: name, type: declared))
              return
            }
            let target = try DraftFilePicker.destination(name)
            do {
              try FileManager.default.copyItem(at: url, to: target)
              try DraftFilePicker.protect(target)
            } catch {
              RegistrationStore.discardPickedDraftFile(target)
              throw error
            }
            continuation.resume(returning: pickedFile(target, name: name, type: declared))
          } catch {
            continuation.resume(throwing: error)
          }
        }
      }
    }
  }

  private final class DocumentDelegate: NSObject, UIDocumentPickerDelegate {
    let finish: @MainActor (Result<[[String: String]], any Error>) -> Void
    // The pick's first callback answers it; a later one would move its files in again.
    private var answered = false
    init(finish: @escaping @MainActor (Result<[[String: String]], any Error>) -> Void) {
      self.finish = finish
    }

    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      guard !answered else {
        // The system's copies from a later callback are not kept.
        for url in urls { try? FileManager.default.removeItem(at: url) }
        return
      }
      answered = true
      MainActor.assumeIsolated {
        var files: [[String: String]] = []
        finish(
          Result {
            do {
              // The system already copied the selection; copies past the limit are removed.
              for url in urls.dropFirst(pickLimit) {
                try? FileManager.default.removeItem(at: url)
              }
              for url in urls.prefix(pickLimit) {
                guard !isOversized(url) else {
                  files.append(oversizedFile(url, name: url.lastPathComponent))
                  try? FileManager.default.removeItem(at: url)
                  continue
                }
                let target = try DraftFilePicker.destination(url.lastPathComponent)
                do {
                  try FileManager.default.moveItem(at: url, to: target)
                  try DraftFilePicker.protect(target)
                } catch {
                  RegistrationStore.discardPickedDraftFile(target)
                  throw error
                }
                files.append(pickedFile(target, name: url.lastPathComponent))
              }
              return files
            } catch {
              for file in files {
                if let uri = file["uri"], let url = URL(string: uri) {
                  RegistrationStore.discardPickedDraftFile(url)
                }
              }
              // The system's copies not yet moved, including the one that failed, are not kept
              // either; a copy already moved is gone from its source, so removing it is a no-op.
              for url in urls {
                try? FileManager.default.removeItem(at: url)
              }
              throw error
            }
          })
      }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      guard !answered else { return }
      answered = true
      MainActor.assumeIsolated { finish(.success([])) }
    }
  }
#elseif os(macOS)
  import AppKit

  @MainActor enum DraftFilePicker {
    // Pasting and dropping go through the composer's own text view on Mac; a paste into or drop
    // on the Draft editor page, which never reads file data, asks for the general or drag
    // pasteboard's files here.
    static func pick(_ source: String) async throws -> [[String: String]] {
      if source == "paste" { return try pasted() }
      if source == "drop" {
        let urls =
          NSPasteboard(name: .drag).readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.prefix(pickLimit).map { pickedFile($0) }
      }
      guard source == "photos" || source == "files" else { throw RegistrationError.unavailable }
      let panel = NSOpenPanel()
      panel.canChooseFiles = true
      panel.canChooseDirectories = false
      panel.allowsMultipleSelection = true
      if source == "photos" { panel.allowedContentTypes = [.image] }
      let response: NSApplication.ModalResponse
      if let window = NSApp.keyWindow ?? NSApp.mainWindow {
        response = await panel.beginSheetModal(for: window)
      } else {
        response = panel.runModal()
      }
      guard response == .OK else { return [] }
      return panel.urls.prefix(pickLimit).map { pickedFile($0) }
    }

    // As the composer's text view pastes: the pasteboard's files, read in place as chosen ones
    // are, or else its PNG or TIFF images, copied as files without a name, which JavaScript gives.
    private static func pasted() throws -> [[String: String]] {
      let pasteboard = NSPasteboard.general
      let urls =
        pasteboard.readObjects(
          forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
      if !urls.isEmpty { return urls.prefix(pickLimit).map { pickedFile($0) } }
      let images = (pasteboard.pasteboardItems ?? []).lazy.compactMap { item in
        item.availableType(from: [.png, .tiff]).flatMap { type in
          item.data(forType: type).map { (type == .png ? UTType.png : UTType.tiff, $0) }
        }
      }.prefix(pickLimit)
      var files: [[String: String]] = []
      do {
        for (type, data) in images {
          let name = "image.\(type.preferredFilenameExtension ?? "")"
          let folder = RegistrationStore.pickedDraftFiles.appendingPathComponent(
            UUID().uuidString)
          let target = folder.appendingPathComponent(name)
          guard data.count <= PrivateInboxStore.draftAssetLimit else {
            files.append(oversizedFile(target, name: "", type: type))
            continue
          }
          try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
          do {
            try data.write(to: target)
          } catch {
            RegistrationStore.discardPickedDraftFile(target)
            throw error
          }
          files.append(pickedFile(target, name: "", type: type))
        }
        return files
      } catch {
        for file in files {
          if let uri = file["uri"], let url = URL(string: uri) {
            RegistrationStore.discardPickedDraftFile(url)
          }
        }
        throw error
      }
    }
  }
#endif
