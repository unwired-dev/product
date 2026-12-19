import Foundation

// Keep the readable copy only for the lifetime of the system Save to Files panel.
// Startup removes remnants from a terminated application.
@MainActor public func withMessagePDF(
  _ bytes: Data, subject: String,
  present: @MainActor (URL) async throws -> Bool
) async throws -> Bool {
  var stem = subject.components(
    separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters)
  )
  .joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
  if stem.lowercased().hasSuffix(".pdf") { stem.removeLast(4) }
  var name = ""
  var remaining = 251
  // File URLs on Apple filesystems can expose decomposed accents.
  for character in stem.decomposedStringWithCanonicalMapping {
    remaining -= character.utf8.count
    guard remaining >= 0 else { break }
    name.append(character)
  }
  name = (name.isEmpty ? "Message" : name) + ".pdf"
  return try await withExport(
    bytes, named: name, under: PrivateInboxStore.Staging.application.messagePDFExports,
    present: present)
}

@MainActor public func withRecoveryKeyFile(
  _ contents: String, named name: String, present: @MainActor (URL) async throws -> Bool
) async throws -> Bool {
  try await withExport(
    Data(contents.utf8), named: name,
    under: PrivateInboxStore.Staging.application.recoveryKeyExports, present: present)
}

@MainActor private func withExport(
  _ data: Data, named name: String, under root: URL,
  present: @MainActor (URL) async throws -> Bool
) async throws -> Bool {
  let file = try stageExport(data, named: name, under: root)
  defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
  return try await present(file)
}

// Writes `data` as `name` in a new folder under `root` for a system picker to copy, the folders
// readable by this user only (0700) and the file too (0600). A file name cannot hold a slash or a
// colon, so each becomes a hyphen; an empty, "." or ".." name is refused. Returns the file; remove
// its folder once the picker closes.
func stageExport(_ data: Data, named name: String, under root: URL) throws -> URL {
  let safe = name.components(separatedBy: CharacterSet(charactersIn: "/:")).joined(separator: "-")
  guard !["", ".", ".."].contains(safe) else { throw CocoaError(.fileWriteInvalidFileName) }
  let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
  try FileManager.default.createDirectory(
    at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  let file = folder.appending(path: safe)
  do {
    // Created 0600 and empty, so the contents are never readable by anyone else.
    let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    #if os(iOS)
      try FileManager.default.setAttributes(
        [.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
    #endif
    try handle.write(contentsOf: data)
    try handle.close()
  } catch {
    try? FileManager.default.removeItem(at: folder)
    throw error
  }
  return file
}
