import Foundation
import Testing

@testable import PrivateInbox

struct StagedExportTests {
  // A staged Recovery Key is readable by this user only, in its own folder under the export root,
  // under a name that cannot reach outside that folder.
  @Test func stagesOwnerOnlyUnderASanitizedName() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).appendingPathComponent("RecoveryKeyExports")
    defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

    let file = try stageExport(Data("key".utf8), named: "../Recovery: Key.txt", under: root)

    #expect(file.lastPathComponent == "..-Recovery- Key.txt")
    #expect(file.deletingLastPathComponent().deletingLastPathComponent().path == root.path)
    #expect(try Data(contentsOf: file) == Data("key".utf8))
    for (url, mode) in [
      (root, 0o700), (file.deletingLastPathComponent(), 0o700), (file, 0o600),
    ] {
      let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
      #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == mode)
    }
  }

  @Test(arguments: ["", ".", ".."])
  func refusesANameThatIsNoFile(name: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }

    #expect(throws: CocoaError.self) {
      try stageExport(Data("key".utf8), named: name, under: root)
    }
    #expect(!FileManager.default.fileExists(atPath: root.path))
  }

  // A write that fails after the staging folder exists leaves no folder behind.
  @Test func removesItsFolderWhenTheWriteFails() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }

    #expect(throws: (any Error).self) {
      try stageExport(Data("key".utf8), named: String(repeating: "k", count: 256), under: root)
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
  }
}
