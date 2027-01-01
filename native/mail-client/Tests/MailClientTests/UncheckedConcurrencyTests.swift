#if os(macOS)
  import Foundation
  import Testing

  // `@unchecked Sendable` and `nonisolated(unsafe)` turn off data-race checking. The comment
  // directly above each one states the invariant that makes it safe.
  @Test func uncheckedConcurrencyStatesItsInvariant() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../..").standardizedFileURL
    var missing: [String] = []
    for folder in [
      "native/mail-client/Sources", "native/message-editor/Sources",
      "native/private-inbox/Sources", "apps/apple/Shared", "apps/apple/iOS", "apps/apple/macOS",
    ] {
      let directory = root.appending(path: folder).path
      for file in try FileManager.default.subpathsOfDirectory(atPath: directory)
      where file.hasSuffix(".swift") {
        let lines = try String(contentsOfFile: "\(directory)/\(file)", encoding: .utf8)
          .split(separator: "\n", omittingEmptySubsequences: false)
          .map { $0.trimmingCharacters(in: .whitespaces) }
        for (index, line) in lines.enumerated()
        where !line.hasPrefix("//")
          && (line.contains("@unchecked Sendable") || line.contains("nonisolated(unsafe)"))
          && (index == 0 || !lines[index - 1].hasPrefix("//"))
        {
          missing.append("\(folder)/\(file):\(index + 1)")
        }
      }
    }
    #expect(missing.isEmpty, "State why each is safe in a comment above it: \(missing)")
  }
#endif
