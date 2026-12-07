import Foundation

// Writes `data` as `name` in a new folder under `root` for a system picker to copy, the folders
// readable by this user only (0700) and the file too (0600). A file name cannot hold a slash or a
// colon, so each becomes a hyphen; an empty, "." or ".." name is refused. Returns the file; remove
// its folder once the picker closes.
func stageExport(_ data: Data, named name: String, under root: URL) throws -> URL {
  let safe = name.components(separatedBy: CharacterSet(charactersIn: "/:")).joined(separator: "-")
  guard !["", ".", ".."].contains(safe) else { throw CocoaError(.fileWriteInvalidFileName) }
  let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(
    at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  let file = folder.appendingPathComponent(safe)
  do {
    try data.write(to: file, options: [.withoutOverwriting, .completeFileProtection])
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  } catch {
    try? FileManager.default.removeItem(at: folder)
    throw error
  }
  return file
}
