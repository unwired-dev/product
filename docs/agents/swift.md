# Swift conventions

These rules cover Swift in `native/` and `apps/apple`. Load the global
`write-swift` skill before writing Swift. The
[Swift client architecture](../architecture/swift-client-architecture.md) owns
the targets, allowed imports, actors and build commands; read the module
contract of each target you change.

Swift work is done when every package you touched builds with its tests, the
affected tests pass and the build prints no warnings. If you changed code that
also compiles for iOS, the iOS pilot build must pass too.

## Isolation depends on the target

The same source means different things in different targets. `MailPresentation`
defaults to the main actor (`defaultIsolation` in
[its manifest](../../native/mail-client/Package.swift)). The pilot apps also
default to the main actor, and with `SWIFT_APPROACHABLE_CONCURRENCY` a
nonisolated `async` function runs on its caller's actor
([project generator](../../apps/apple/create-project.rb)). Every other target,
`PrivateInbox` included, is nonisolated by default. Before you move code
between targets or act on a concurrency error, check which default applies.

Fix a concurrency error at its cause. Make shared data `Sendable` with value
types and `let`, run the work on the isolation that owns the state, or pass
values rather than references.

`@unchecked Sendable` and `nonisolated(unsafe)` are only for types whose safety
the compiler cannot see, such as state guarded by a lock or a serial queue, or
an immutable `NSObject`. The comment directly above each one states that
invariant. `UncheckedConcurrencyTests` enforces this in the package sources
and `apps/apple`.

Use `MainActor.assumeIsolated` only in callbacks the framework documents as
delivered on the main thread. Keep blocking work off the main actor and off
the cooperative pool: file locks, DNS lookups and semaphore waits. That is
where earlier hangs came from
([#3348](https://github.com/unwired-dev/product/issues/3348),
[#3349](https://github.com/unwired-dev/product/issues/3349)).

## Warnings fail the build

Both packages treat every warning as an error (`treatAllWarnings` in each
manifest), and so do the pilot app targets (`SWIFT_TREAT_WARNINGS_AS_ERRORS`).
Fix the cause.

Demote a diagnostic group only in one target's `swiftSettings`, and only for
one of two reasons: the compiler reports a false positive, or the code
deliberately keeps an API. Add a comment naming the reason. `PrivateInbox`
keeps `DeprecatedDeclaration` as a warning for one deprecated iOS call; add no
new deprecated calls.

## Build and test fast

Run from the repository root and wrap each command in
`zsh scripts/with-native-build-lock.zsh`.

- **Fresh worktree:** `native/mail-client` resolves from the vault's lockfile.
  Copy it first with `cp native/private-inbox/Package.resolved native/mail-client/`
  or generate the pilot project. Without it, `--force-resolved-versions` fails.
- **Compile check:** `swift build --package-path <package> --build-tests --force-resolved-versions`
- **One test:** `swift test --package-path <package> --force-resolved-versions --filter <name>`
- **iOS-only code:** `swift build` compiles for macOS only. Code under
  `#if os(iOS)` and iOS deprecations reach the compiler only in the
  `UnwiredMobile` build from the [pilot commands](../architecture/swift-client-architecture.md#build-the-pilot).
- **Errors only:** add `-quiet` to `xcodebuild` to print only warnings and
  errors.
- **Keychain:** unsigned `swift test` has no Keychain, so vault tests that
  reach it fail with `.unavailable`. They run signed through
  `zsh native/private-inbox/integration/test.zsh ios`. Report them as deferred
  when you cannot run that.

## Check APIs in the SDK

The SDKs (iOS, iPadOS and macOS 27, Swift 6.4) are newer than most Swift you
have seen. Before you use an API this repository does not already call, find
its declaration and availability in the SDK interfaces. Many SwiftUI symbols
live in `SwiftUICore`, so search every framework:

```sh
grep -rn 'func glassEffect' "$(xcrun --sdk iphoneos --show-sdk-path)"/System/Library/Frameworks/*/Modules/*.swiftmodule/arm64e-apple-ios.swiftinterface
```

For macOS, use `--sdk macosx` and `arm64e-apple-macos.swiftinterface`.
