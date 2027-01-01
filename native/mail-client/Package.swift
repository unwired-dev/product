// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "MailClient",
  platforms: [.iOS("27.0"), .macOS("27.0")],
  products: [
    .library(name: "MailDomain", targets: ["MailDomain"]),
    .library(name: "MailEngine", targets: ["MailEngine"]),
    .library(name: "AppleAdapters", targets: ["AppleAdapters"]),
    .library(name: "MailPresentation", targets: ["MailPresentation"]),
    .library(name: "MailScenarios", targets: ["MailScenarios"]),
  ],
  dependencies: [.package(path: "../message-editor"), .package(path: "../private-inbox")],
  targets: [
    .target(
      name: "MailDomain",
      dependencies: [.product(name: "MessageDocument", package: "message-editor")]),
    .target(name: "MailContent", dependencies: ["MailDomain"]),
    .target(
      name: "MailEngine",
      dependencies: [
        "MailDomain", "MailContent", .product(name: "MessageDocument", package: "message-editor"),
      ]),
    .target(
      name: "AppleAdapters",
      dependencies: ["MailDomain", .product(name: "PrivateInbox", package: "private-inbox")]),
    .target(
      name: "MailPresentation",
      dependencies: [
        "MailDomain", "MailEngine", .product(name: "MessageDocument", package: "message-editor"),
        .product(name: "MessageEditor", package: "message-editor"),
      ],
      swiftSettings: [.defaultIsolation(MainActor.self)]),
    .target(name: "MailScenarios", dependencies: ["MailDomain"]),
    .testTarget(
      name: "MailClientTests",
      dependencies: [
        "MailDomain", "MailContent", "MailEngine", "MailPresentation", "AppleAdapters",
        "MailScenarios", .product(name: "MessageDocument", package: "message-editor"),
        .product(name: "MessageEditor", package: "message-editor"),
        .product(name: "PrivateInbox", package: "private-inbox"),
      ]),
  ]
)

// A warning fails the build.
for target in package.targets {
  target.swiftSettings = [.treatAllWarnings(as: .error)] + (target.swiftSettings ?? [])
}
