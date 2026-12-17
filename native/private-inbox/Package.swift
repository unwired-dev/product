// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "PrivateInbox",
  platforms: [.macOS("27.0"), .iOS("27.0")],
  products: [.library(name: "PrivateInbox", targets: ["PrivateInbox"])],
  dependencies: [
    .package(url: "https://github.com/google/GoogleSignIn-iOS.git", exact: "10.0.0"),
    // Sentry 9.30.2 is a permanently disconnected native crash collector.
    .package(
      url: "https://github.com/getsentry/sentry-cocoa.git",
      revision: "4bb2282661ee6ca2212aa01d19a1214394cd3c45"),
    // SwiftMail 1.18.0. It pins swift-nio-imap to a revision, so SwiftPM accepts it only by
    // revision; the hosts and the storage probe pin the same commit.
    .package(
      url: "https://github.com/Cocoanetics/SwiftMail.git",
      revision: "3b09f6e7de8273c19fb5c8f296cd2bdecc55c99e"),
    // swift-log 1.16.1, the version SwiftMail resolves, so its logs can be silenced.
    .package(
      url: "https://github.com/apple/swift-log.git",
      revision: "4038b6a4f74a1426f47eb1dd5b4bb5628a15d597"),
  ],
  targets: [
    .target(
      name: "PrivateInbox",
      dependencies: [
        .product(name: "GoogleSignIn", package: "GoogleSignIn-iOS"),
        .product(name: "Sentry", package: "sentry-cocoa"),
        .product(name: "SwiftMail", package: "SwiftMail"),
        .product(name: "Logging", package: "swift-log"),
      ],
      // MicrosoftAuthentication's fallback anchor still calls UIWindow(), deprecated in iOS 26.
      swiftSettings: [.treatWarning("DeprecatedDeclaration", as: .warning)]),
    .testTarget(
      name: "PrivateInboxTests", dependencies: ["PrivateInbox"],
      // Swift 6.4.4 calls `try` and `await` unnecessary on async throwing calls inside the
      // certification test's local functions.
      swiftSettings: [.treatWarning("UnnecessaryEffectMarker", as: .warning)]),
  ]
)

// A warning fails the build. Settings a target declares can relax one diagnostic group.
for target in package.targets {
  target.swiftSettings = [.treatAllWarnings(as: .error)] + (target.swiftSettings ?? [])
}
