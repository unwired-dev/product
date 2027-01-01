// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "MessageEditor",
  platforms: [.iOS("27.0"), .macOS("27.0")],
  products: [
    .library(name: "MessageDocument", targets: ["MessageDocument"]),
    .library(name: "MessageEditor", targets: ["MessageEditor"]),
  ],
  targets: [
    .target(name: "MessageDocument"),
    .target(
      name: "MessageEditor", dependencies: ["MessageDocument"],
      swiftSettings: [.defaultIsolation(MainActor.self)]),
    .testTarget(name: "MessageEditorTests", dependencies: ["MessageDocument", "MessageEditor"]),
  ]
)

// A warning fails the build.
for target in package.targets {
  target.swiftSettings = [.treatAllWarnings(as: .error)] + (target.swiftSettings ?? [])
}
