#if os(macOS)
  import Foundation
  import Testing

  // Swift can see transitive modules even when they aren't declared as direct dependencies.
  // Ask the compiler about each platform so attributes and scoped imports are handled too.
  @Test(arguments: ["macosx", "iphoneos"])
  func directImports(sdk: String) throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../..").standardizedFileURL
    let graph = try JSONDecoder().decode(
      [String: [String]].self,
      from: Data(contentsOf: root.appending(path: "apps/apple/imports.json")))
    let mobile = sdk == "iphoneos"
    let triple = mobile ? "arm64-apple-ios27.0" : "arm64-apple-macosx27.0"
    let app = mobile ? "UnwiredMobile" : "UnwiredMac"
    let modules = Set(graph.keys)
    for (target, allowed) in graph {
      let folders: [String]
      switch target {
      case "PrivateInbox":
        folders = ["native/private-inbox/Sources/PrivateInbox"]
      case "UnwiredMobile", "UnwiredMac":
        guard target == app else { continue }
        folders = ["apps/apple/Shared", mobile ? "apps/apple/iOS" : "apps/apple/macOS"]
      default:
        folders = ["native/mail-client/Sources/\(target)"]
      }
      let sources = try folders.flatMap { folder in
        let directory = root.appending(path: folder).path
        return try FileManager.default.subpathsOfDirectory(atPath: directory)
          .filter { $0.hasSuffix(".swift") }.map { "\(directory)/\($0)" }
      }
      let compiler = Process()
      compiler.executableURL = URL(filePath: "/usr/bin/xcrun")
      compiler.arguments =
        [
          "--sdk", sdk, "swiftc", "-frontend", "-emit-imported-modules", "-swift-version", "6",
          "-target", triple,
        ] + modules.flatMap { ["-module-can-import", $0] } + sources
      let output = Pipe()
      compiler.standardOutput = output
      try compiler.run()
      let data = output.fileHandleForReading.readDataToEndOfFile()
      compiler.waitUntilExit()
      try #require(compiler.terminationStatus == 0)
      let imports = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
      let forbidden = modules.intersection(imports).subtracting(allowed)
      #expect(forbidden.isEmpty, "\(target) imports \(forbidden)")
    }
  }
#endif
