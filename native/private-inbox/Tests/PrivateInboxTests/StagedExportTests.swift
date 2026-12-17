import Foundation
import Testing

@testable import PrivateInbox

struct StagedExportTests {
  @Test @MainActor func messagePDFLimitsTheNameAndDiscardsTheProtectedCopy() async throws {
    let subject = "Ana/Lisbon:" + String(repeating: "č", count: 160) + ".PDF"
    var shown: URL?
    let saved = try await withMessagePDF(Data("synthetic".utf8), subject: subject) { file in
      shown = file
      #expect(file.lastPathComponent.hasPrefix("Ana-Lisbon-"))
      #expect(file.lastPathComponent.hasSuffix(".pdf") && file.lastPathComponent.utf8.count <= 255)
      let contents = try Data(contentsOf: file)
      #expect(contents == Data("synthetic".utf8))
      return false
    }
    let copy = try #require(shown)
    #expect(
      !saved && !FileManager.default.fileExists(atPath: copy.deletingLastPathComponent().path))
    let completed = try await withMessagePDF(Data(), subject: "") { file in
      shown = file
      #expect(file.lastPathComponent == "Message.pdf")
      return true
    }
    let exported = try #require(shown)
    #expect(completed && !FileManager.default.fileExists(atPath: exported.path))
    do {
      _ = try await withMessagePDF(Data(), subject: "lease.docx") { file in
        shown = file
        #expect(file.lastPathComponent == "lease.docx.pdf")
        throw CancellationError()
      }
      Issue.record("Expected cancellation")
    } catch is CancellationError {}
    let cancelled = try #require(shown)
    #expect(
      cancelled != copy
        && !FileManager.default.fileExists(atPath: cancelled.deletingLastPathComponent().path))
  }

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
