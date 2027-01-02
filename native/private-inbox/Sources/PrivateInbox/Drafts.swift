import Foundation
import ImageIO
import UniformTypeIdentifiers

// The signed-in Product Account's Drafts for TypeScript's composer. They need no Gmail access, so
// they open offline and while a mailbox waits for authorization; an account that is pending or
// being removed has none.
extension RegistrationStore {
  func draftOwner(pending: Bool = false) throws -> (PrivateInboxStore, String) {
    guard let mailCache else { throw RegistrationError.unavailable }
    guard let saved = try load(), saved.accountRemoval == nil, let product = saved.product,
      (product.pending == true) == pending
    else { throw PrivateInboxError.mailboxInvalidated }
    return (mailCache, product.productAccountId)
  }

  func draftWork<Value: Sendable>(
    pending: Bool = false,
    _ work: @escaping @Sendable (PrivateInboxStore, String) throws -> Value
  ) async throws -> (String, Value) {
    let (store, owner) = try draftOwner(pending: pending)
    guard store.isProtectedDataAvailable() else { throw PrivateInboxError.locked }
    let value: Value
    do {
      value = try await store.perform { try work($0, owner) }
    } catch {
      guard store.isProtectedDataAvailable() else { throw PrivateInboxError.locked }
      throw error
    }
    guard store.isProtectedDataAvailable() else { throw PrivateInboxError.locked }
    let (_, current) = try draftOwner(pending: pending)
    guard current == owner else { throw PrivateInboxError.mailboxInvalidated }
    return (owner, value)
  }

  func openDrafts() async throws -> [String: Any] {
    let (owner, opened) = try await draftWork { try $0.openDraftDocument(owner: $1) }
    return ["owner": owner, "revision": opened.revision, "document": opened.document ?? NSNull()]
  }

  // A save read for another Product Account, or after its removal began, changes nothing.
  func commitDrafts(
    owner: String, expectedRevision: Int, document: String, keep: [String] = []
  )
    async throws -> [String: Any]
  {
    let (_, revision) = try await draftWork { store, current in
      guard owner == current else { throw PrivateInboxError.mailboxInvalidated }
      return try store.commitDraftDocument(
        owner: owner, expectedRevision: expectedRevision, document: document, keep: keep)
    }
    return ["owner": owner, "revision": revision]
  }

  // Mail Templates stay on this device until Product Sync carries them.
  func openMailTemplates() async throws -> [String: Any] {
    let (owner, opened) = try await draftWork { try $0.openMailTemplateDocument(owner: $1) }
    return ["owner": owner, "revision": opened.revision, "document": opened.document ?? NSNull()]
  }

  func commitMailTemplates(owner: String, expectedRevision: Int, document: String) async throws
    -> [String: Any]
  {
    let (_, revision) = try await draftWork { store, current in
      guard owner == current else { throw PrivateInboxError.mailboxInvalidated }
      return try store.commitMailTemplateDocument(
        owner: owner, expectedRevision: expectedRevision, document: document)
    }
    return ["owner": owner, "revision": revision]
  }

  // Blocked Senders stay on this device until Product Sync carries them.
  func openBlockedSenders() async throws -> [String: Any] {
    let (owner, opened) = try await draftWork { try $0.openBlockedSenderDocument(owner: $1) }
    return ["owner": owner, "revision": opened.revision, "document": opened.document ?? NSNull()]
  }

  func commitBlockedSenders(owner: String, expectedRevision: Int, document: String) async throws
    -> [String: Any]
  {
    let (_, revision) = try await draftWork { store, current in
      guard owner == current else { throw PrivateInboxError.mailboxInvalidated }
      return try store.commitBlockedSenderDocument(
        owner: owner, expectedRevision: expectedRevision, document: document)
    }
    return ["owner": owner, "revision": revision]
  }

  // Inbox presentation preferences stay on this device until Product Sync carries them.
  func openInboxPreferences() async throws -> [String: Any] {
    let (owner, opened) = try await draftWork { try $0.openInboxPreferenceDocument(owner: $1) }
    return ["owner": owner, "revision": opened.revision, "document": opened.document ?? NSNull()]
  }

  func commitInboxPreferences(owner: String, expectedRevision: Int, document: String) async throws
    -> [String: Any]
  {
    let (_, revision) = try await draftWork { store, current in
      guard owner == current else { throw PrivateInboxError.mailboxInvalidated }
      return try store.commitInboxPreferenceDocument(
        owner: owner, expectedRevision: expectedRevision, document: document)
    }
    return ["owner": owner, "revision": revision]
  }

  // Reading preferences stay on this device until Product Sync carries them.
  func openReadingPreferences() async throws -> [String: Any] {
    let (owner, opened) = try await draftWork { try $0.openReadingPreferenceDocument(owner: $1) }
    return ["owner": owner, "revision": opened.revision, "document": opened.document ?? NSNull()]
  }

  func commitReadingPreferences(owner: String, expectedRevision: Int, document: String) async throws
    -> [String: Any]
  {
    let (_, revision) = try await draftWork { store, current in
      guard owner == current else { throw PrivateInboxError.mailboxInvalidated }
      return try store.commitReadingPreferenceDocument(
        owner: owner, expectedRevision: expectedRevision, document: document)
    }
    return ["owner": owner, "revision": revision]
  }

  // Compose preferences stay on this device until Product Sync carries them.
  func openComposePreferences() async throws -> [String: Any] {
    let (owner, opened) = try await draftWork { try $0.openComposePreferenceDocument(owner: $1) }
    return ["owner": owner, "revision": opened.revision, "document": opened.document ?? NSNull()]
  }

  func commitComposePreferences(owner: String, expectedRevision: Int, document: String) async throws
    -> [String: Any]
  {
    let (_, revision) = try await draftWork { store, current in
      guard owner == current else { throw PrivateInboxError.mailboxInvalidated }
      return try store.commitComposePreferenceDocument(
        owner: owner, expectedRevision: expectedRevision, document: document)
    }
    return ["owner": owner, "revision": revision]
  }

  // Pins stay on this device until Product Sync carries them.
  func openPins() async throws -> [String: Any] {
    let (owner, opened) = try await draftWork { try $0.openPinDocument(owner: $1) }
    return ["owner": owner, "revision": opened.revision, "document": opened.document ?? NSNull()]
  }

  func commitPins(owner: String, expectedRevision: Int, document: String) async throws
    -> [String: Any]
  {
    let (_, revision) = try await draftWork { store, current in
      guard owner == current else { throw PrivateInboxError.mailboxInvalidated }
      return try store.commitPinDocument(
        owner: owner, expectedRevision: expectedRevision, document: document)
    }
    return ["owner": owner, "revision": revision]
  }

  // Sent unsubscribe requests stay on this device: they are never uploaded or synchronized.
  func openUnsubscribeRequests() async throws -> [String: Any] {
    let (owner, opened) = try await draftWork { try $0.openUnsubscribeRequestDocument(owner: $1) }
    return ["owner": owner, "revision": opened.revision, "document": opened.document ?? NSNull()]
  }

  func commitUnsubscribeRequests(owner: String, expectedRevision: Int, document: String)
    async throws -> [String: Any]
  {
    let (_, revision) = try await draftWork { store, current in
      guard owner == current else { throw PrivateInboxError.mailboxInvalidated }
      return try store.commitUnsubscribeRequestDocument(
        owner: owner, expectedRevision: expectedRevision, document: document)
    }
    return ["owner": owner, "revision": revision]
  }

  // Mac Inbox window places stay on this device: they are never uploaded or synchronized.
  func openWindowPlaces() async throws -> [String: Any] {
    let (owner, opened) = try await draftWork { try $0.openWindowPlaceDocument(owner: $1) }
    return ["owner": owner, "revision": opened.revision, "document": opened.document ?? NSNull()]
  }

  func commitWindowPlaces(owner: String, expectedRevision: Int, document: String)
    async throws -> [String: Any]
  {
    let (_, revision) = try await draftWork { store, current in
      guard owner == current else { throw PrivateInboxError.mailboxInvalidated }
      return try store.commitWindowPlaceDocument(
        owner: owner, expectedRevision: expectedRevision, document: document)
    }
    return ["owner": owner, "revision": revision]
  }

  // Saved Searches stay on this device until Private Sync carries them.
  func openSavedSearches() async throws -> [String: Any] {
    let (owner, opened) = try await draftWork { try $0.openSavedSearchDocument(owner: $1) }
    return ["owner": owner, "revision": opened.revision, "document": opened.document ?? NSNull()]
  }

  func commitSavedSearches(owner: String, expectedRevision: Int, document: String)
    async throws -> [String: Any]
  {
    let (_, revision) = try await draftWork { store, current in
      guard owner == current else { throw PrivateInboxError.mailboxInvalidated }
      return try store.commitSavedSearchDocument(
        owner: owner, expectedRevision: expectedRevision, document: document)
    }
    return ["owner": owner, "revision": revision]
  }

  // Send Reminders stay on this device until Product Sync carries them.
  func openSendReminders() async throws -> [String: Any] {
    let (owner, opened) = try await draftWork { try $0.openSendReminderDocument(owner: $1) }
    return ["owner": owner, "revision": opened.revision, "document": opened.document ?? NSNull()]
  }

  func commitSendReminders(owner: String, expectedRevision: Int, document: String) async throws
    -> [String: Any]
  {
    let (_, revision) = try await draftWork { store, current in
      guard owner == current else { throw PrivateInboxError.mailboxInvalidated }
      return try store.commitSendReminderDocument(
        owner: owner, expectedRevision: expectedRevision, document: document)
    }
    return ["owner": owner, "revision": revision]
  }

  // Composer recovery records stay on this device: they are never uploaded or synchronized.
  func openComposerRecovery() async throws -> [String: Any] {
    let (owner, records) = try await draftWork { try $0.openComposerRecovery(owner: $1) }
    return ["owner": owner, "records": records.map { ["id": $0.id, "document": $0.document] }]
  }

  func writeComposerRecovery(owner: String, id: String, document: String, assets: [String])
    async throws -> [String: Any]
  {
    _ = try await draftWork { store, current in
      guard owner == current else { throw PrivateInboxError.mailboxInvalidated }
      try store.writeComposerRecovery(owner: owner, id: id, document: document, assets: assets)
    }
    return ["owner": owner]
  }

  // Needs no key, so it also runs while the device is locked.
  func removeComposerRecovery(id: String, matching token: String? = nil) async throws {
    guard let mailCache else { return }
    try await mailCache.perform { try $0.removeComposerRecovery(id: id, matching: token) }
  }

  // Files the system pickers copied for this process; launch removes any left behind.
  nonisolated public static var pickedDraftFiles: URL {
    PrivateInboxStore.Staging.application.pickedDraftFiles
  }

  // Only the picker owns immediate UUID subfolders of its root; a similar path is not ours.
  nonisolated static func isPickedDraftFile(_ file: URL) -> Bool {
    let folder = file.standardizedFileURL.deletingLastPathComponent()
    return file.isFileURL
      && folder.deletingLastPathComponent() == pickedDraftFiles.standardizedFileURL
      && UUID(uuidString: folder.lastPathComponent) != nil
  }

  nonisolated public static func discardPickedDraftFile(_ file: URL) {
    guard isPickedDraftFile(file) else { return }
    try? FileManager.default.removeItem(at: file.standardizedFileURL.deletingLastPathComponent())
  }

  // JavaScript names a file only as a picker's copy or, on Mac, a file outside this app's own
  // container that the person chose or dropped. Any other path, such as a Downloaded Attachment's
  // plaintext, is refused, so it cannot skip that attachment's mailbox generation check.
  nonisolated static func allowsDraftFile(_ file: URL) -> Bool {
    if isPickedDraftFile(file) { return true }
    #if os(macOS)
      return outsideContainer(file)
    #else
      return false
    #endif
  }

  nonisolated private static func outsideContainer(_ file: URL) -> Bool {
    let resolved = { (url: URL) in url.standardizedFileURL.resolvingSymlinksInPath().path }
    let container = resolved(URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true))
    let path = resolved(file)
    return file.isFileURL && path != container && !path.hasPrefix(container + "/")
  }

  // SwiftUI supplies a scoped document URL rather than the bridge picker's staged file.
  nonisolated static func pickedBytes(_ url: URL) throws -> Data {
    #if os(iOS)
      guard url.startAccessingSecurityScopedResource() else { throw PrivateInboxError.unavailable }
      defer { url.stopAccessingSecurityScopedResource() }
      let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
      guard outsideContainer(url), values.isRegularFile == true, let size = values.fileSize
      else { throw PrivateInboxError.unavailable }
      guard size <= PrivateInboxStore.draftAssetLimit else { throw PrivateInboxError.tooLarge }
      // Make the picker copy under complete protection. Never leave plaintext after import.
      let folder = pickedDraftFiles.appending(path: UUID().uuidString, directoryHint: .isDirectory)
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.complete])
      defer { try? FileManager.default.removeItem(at: folder) }
      let file = folder.appending(path: "selection")
      try FileManager.default.copyItem(at: url, to: file)
      try FileManager.default.setAttributes(
        [.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
    #else
      guard outsideContainer(url) else { throw PrivateInboxError.unavailable }
      let file = url
    #endif
    guard allowsDraftFile(file) else { throw PrivateInboxError.unavailable }
    return try draftFileBytes(file) { _ in }
  }

  // Copies an asset's bytes into Draft storage for `owner`: a picked or dropped file, pasted
  // `data:` bytes, or a Downloaded Attachment of a current mailbox generation. The Draft keeps
  // only the bytes, never the mailbox they came from. A file's read reports its fraction to
  // `progress` at each whole percent; `data:` bytes report none.
  func importDraftAsset(
    owner: String, id: String, source: [String: Any],
    progress: @escaping @Sendable (Double) -> Void = { _ in }
  ) async throws -> [String: Any] {
    let kind = source["kind"] as? String
    var file: URL?
    var data: String?
    switch kind {
    case "file":
      guard let uri = source["uri"] as? String else { throw RegistrationError.unavailable }
      let chosen = uri.hasPrefix("file:") ? URL(string: uri) : URL(fileURLWithPath: uri)
      guard let chosen, Self.allowsDraftFile(chosen) else { throw RegistrationError.unavailable }
      file = chosen
    case "data":
      data = source["uri"] as? String
    case "received":
      guard let mailbox = source["mailbox"] as? [String: Any],
        let connection = mailbox["connection"] as? String,
        let address = mailbox["address"] as? String,
        let generation = mailbox["generation"] as? String,
        let name = source["file"] as? String
      else { throw RegistrationError.unavailable }
      file = try await attachmentFile(
        connection: connection, address: address, generation: generation, file: name)
    default:
      throw RegistrationError.unavailable
    }
    guard file != nil || data != nil else { throw RegistrationError.unavailable }
    let (_, imported) = try await draftWork { [file, data] store, current in
      guard owner == current else { throw PrivateInboxError.mailboxInvalidated }
      let bytes =
        try file.map { try Self.draftFileBytes($0, progress: progress) }
        ?? Self.draftDataBytes(data ?? "")
      return try store.importDraftAsset(owner: owner, id: id, bytes: bytes)
    }
    // A failed import keeps a picked copy for Try Again; JavaScript discards it, or launch does.
    if let file { Self.discardPickedDraftFile(file) }
    return ["owner": owner, "size": imported.size, "digest": imported.digest]
  }

  // Reads a file in bounded chunks, so its import can report progress.
  nonisolated private static func draftFileBytes(_ url: URL, progress: (Double) -> Void) throws
    -> Data
  {
    // A file the person dropped or chose stays readable while this process holds its grant.
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard values.isRegularFile == true else { throw PrivateInboxError.unavailable }
    let size = values.fileSize ?? 0
    guard size <= PrivateInboxStore.draftAssetLimit else { throw PrivateInboxError.tooLarge }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var bytes = Data(capacity: size)
    var reported = -1
    while let next = try handle.read(upToCount: 1 << 20), !next.isEmpty {
      bytes.append(next)
      guard bytes.count <= PrivateInboxStore.draftAssetLimit else {
        throw PrivateInboxError.tooLarge
      }
      // A file that grew while it was read reports no more than all of it.
      let percent = size > 0 ? min(100, bytes.count * 100 / size) : 0
      if percent > reported {
        reported = percent
        progress(Double(percent) / 100)
      }
    }
    return bytes
  }

  nonisolated private static func draftDataBytes(_ uri: String) throws -> Data {
    guard uri.hasPrefix("data:"), let comma = uri.firstIndex(of: ","),
      uri[..<comma].hasSuffix(";base64")
    else { throw PrivateInboxError.unavailable }
    let encoded = uri[uri.index(after: comma)...]
    guard encoded.utf8.count <= 4 * ((PrivateInboxStore.draftAssetLimit + 2) / 3) else {
      throw PrivateInboxError.tooLarge
    }
    guard let bytes = Data(base64Encoded: String(encoded)) else {
      throw PrivateInboxError.unavailable
    }
    return bytes
  }

  // Verifies an asset's bytes; with `preview`, returns a thumbnail at most `draftPreviewSize`
  // pixels on its longest side as a PNG `data:` URL for showing an inline image, with the image's
  // own `width` and `height` in pixels after its orientation, so a large image's full bytes never
  // cross the bridge. Undecodable content returns an explicit null URI.
  func readDraftAsset(
    owner: String, id: String, digest: String, type: String, preview: Bool = true
  ) async throws -> [String: Any] {
    let (_, thumbnail) = try await draftWork { store, current in
      guard owner == current else { throw PrivateInboxError.mailboxInvalidated }
      let bytes = try store.readDraftAsset(owner: owner, id: id, digest: digest)
      return preview ? Self.draftThumbnail(bytes) : nil
    }
    guard preview else { return [:] }
    guard let thumbnail else { return ["uri": NSNull()] }
    var read: [String: Any] = [
      "uri": "data:image/png;base64,\(thumbnail.png.base64EncodedString())"
    ]
    if let (width, height) = thumbnail.dimensions {
      read["width"] = width
      read["height"] = height
    }
    return read
  }

  nonisolated static let draftPreviewSize = 256

  // Decodes only as much of the image as the thumbnail needs, honouring its orientation, and reads
  // the full image's dimensions, when it states them, from its properties.
  nonisolated static func draftThumbnail(
    _ bytes: Data
  ) -> (png: Data, dimensions: (width: Int, height: Int)?)? {
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: draftPreviewSize,
        ] as CFDictionary)
    else { return nil }
    let output = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        output, UTType.png.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
    else { return (output as Data, nil) }
    // EXIF orientations 5 to 8 turn the stored image a quarter turn.
    let turned = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
    return (output as Data, turned ? (height, width) : (width, height))
  }

  // Removes bytes no stored Draft names; needs no key, so it also runs while the device is locked.
  func discardDraftAsset(id: String) async throws {
    guard let mailCache else { return }
    try await mailCache.perform { try $0.discardDraftAsset(id: id) }
  }
}
