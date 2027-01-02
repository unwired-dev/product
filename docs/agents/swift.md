# Swift conventions

These rules cover Swift in `native/` and `apps/apple`. Load the global
`write-swift` skill before writing Swift. The
[Swift client architecture](../architecture/swift-client-architecture.md) owns
the targets, allowed imports, actors and build commands; read the module
contract of each target you change.

Swift work is done when every package you touched builds with its tests, the
affected tests pass, the build prints no warnings beyond the
[demoted ones](#warnings-fail-the-build), and swift-format and SwiftLint pass
([Format and lint](#format-and-lint)).
If you changed code that also compiles for iOS, the iOS pilot build must pass
too.

## Load Xcode's skills

Xcode 27 ships agent skills for Apple APIs. Load the one that matches the work
before you start:

- **SwiftUI views** and their performance: `swiftui-specialist`. SwiftUI APIs
  new in the 2027 releases, or build errors from them: `swiftui-whats-new-27`.
- **Text a person sees**, such as formatters, plurals, right-to-left layout and
  longer translations: `localization`.
- **Accessibility audits:** `accessibility-voiceover-specialist`,
  `accessibility-dynamic-type-specialist` and
  `accessibility-sufficient-contrast-specialist`.
- **Layout** across window sizes, split view and Stage Manager:
  `app-resizability`.
- **Tests** you write or change: `modernize-tests`.
- **Hangs and slow code:** `xctrace`.

Where a skill and these guides differ, the guides win:

- **Strings** come from the shared catalogs through `InterfaceCatalog`
  ([SwiftUI conventions](swiftui.md#state-and-data-flow)), not from String
  Catalogs (`.xcstrings`).
- **Colors** come from `MailColors`. A contrast fix that changes a token's value
  changes DESIGN.md and waits for
  [design approval](implementation-review.md#design-approval); using an existing
  token differently is a [small change](implementation-review.md#design-approval).
- **Tests:** migrate an XCTest suite to Swift Testing only when the task asks.
- **Xcode tools:** the skills name Xcode MCP tools such as `XcodeRead`. Use your
  own file tools when those are absent, and keep building with the commands in
  [Build and test fast](#build-and-test-fast).

If the skills are not listed, link each folder under
`$(xcrun agent plugin path --plugin-format claude)/skills` into your agent's
skills directory.

## Isolation depends on the target

The same source means different things in different targets. `MailPresentation`
and `MessageEditor` default to the main actor (`defaultIsolation` in the
[client](../../native/mail-client/Package.swift) and
[editor](../../native/message-editor/Package.swift) manifests). The pilot apps also
default to the main actor, and with `SWIFT_APPROACHABLE_CONCURRENCY` a
nonisolated `async` function runs on its caller's actor
([project generator](../../apps/apple/create-project.rb)). Every other target,
`PrivateInbox` included, is nonisolated by default. Before you move code
between targets or act on a concurrency error, check which default applies.

A closure passed in a property's initial value, `lazy` ones included, can lose
the main actor even in a `@MainActor` type, without a compiler error. Build the
value in a method. A package API that takes a closure for main-actor state
marks the closure's type `@MainActor`.

Fix a concurrency error at its cause. Make shared data `Sendable` with value
types and `let`, run the work on the isolation that owns the state, or pass
values rather than references.

`@unchecked Sendable` and `nonisolated(unsafe)` are only for types whose safety
the compiler cannot see, such as state guarded by a lock or a serial queue, or
an immutable `NSObject`. The comment directly above each one states that
invariant. `UncheckedConcurrencyTests` fails when that comment is missing, in
the package sources and `apps/apple`; review checks that it states the
invariant.

Use `MainActor.assumeIsolated` only in callbacks the framework documents as
delivered on the main thread. Keep blocking work off the main actor and off
the cooperative pool: file locks, DNS lookups and semaphore waits. That is
where earlier hangs came from
([#3348](https://github.com/unwired-dev/product/issues/3348),
[#3349](https://github.com/unwired-dev/product/issues/3349)).

## Reproduce a race or recovery failure

Before changing an async workflow, name the [owner](../architecture/swift-client-architecture.md#module-contracts),
the event that can intervene and the result that must survive. A window
owns its reader selection. The account owns an admitted send even after
the window closes. At each relevant `await`, check what could have changed
before the next UI update, durable write or provider request.

### Mark as Unread during an automatic read

The user sees a read message and chooses **Mark as Unread**. If the
automatic read then rolls back, a queued toggle can reverse the user's
choice ([#4491](https://github.com/unwired-dev/product/issues/4491)).
`markAsUnreadOutlivesTheReadItReverses` in
[ReadOnOpenTests](../../native/mail-client/Tests/MailClientTests/ReadOnOpenTests.swift)
combines two techniques.

1. Use a fresh [Gmail](../../native/mail-client/Tests/MailClientTests/GmailTests.swift)
   fixture. Hold the first write with `duringWrite` and arrange a single
   HTTP 400 with `failWrite`. Release the gate on every exit.
2. Open an unread message with **Immediately**. Use
   [`waitUntil`](../../native/mail-client/Tests/MailClientTests/Wait.swift)
   to observe the optimistic read. Choose **Mark as Unread** on that same
   row, confirm the model is saving, then release the write.
3. Wait for saving to finish and the pending count to reach zero. Check
   that the row is unread and Gmail still has `UNREAD`. The refused write
   should be the only request to modify the message.
4. Repeat with the first write accepted. The explicit action now needs a
   second write to reach the same final state.

After [setup](#build-and-test-fast), run it from the repository root with
the two examples that cover the gate and the refusal separately.
Check that all three names are under `Ran`: the command fails only when
nothing ran, not when one of the names matches no test.

```sh
mise exec -- zsh scripts/test-mail-client.zsh \
  'markAsUnreadOutlivesTheReadItReverses|reselectingKeepsMarkAsUnread|refusedReadKeepsTheNoticeAndUndo'
```

### Choose the fixture for the risk

- **Navigation** — In [ArchiveTests](../../native/mail-client/Tests/MailClientTests/ArchiveTests.swift),
  open a message from a notification, then navigate to Inbox before the
  first snapshot or during a saved-mail lookup. The superseded request
  should leave no selection, error or automatic read.
- **Draft ownership** — Use `DraftFixture.profileFailure` in
  [DraftTests](../../native/mail-client/Tests/MailClientTests/DraftTests.swift)
  to distinguish unavailable storage from a genuinely empty list. In
  [NotificationPolicyTests](../../native/mail-client/Tests/MailClientTests/NotificationPolicyTests.swift),
  give a reminder and its Draft different Mail Profiles. Include the
  reminder's encoded `[profile, draft]` pair in `notifies` so this device
  owns the alert. Even with previews enabled, no alert for that mismatch
  should reach the scheduler.
- **Delivery** — In [SendTests](../../native/mail-client/Tests/MailClientTests/SendTests.swift),
  use `DeliveryFixture.interrupt` to refuse a receipt write. Set `lostWrite`
  to true to commit it and lose the acknowledgement instead. Keep the
  processor alive to test a known answer or call `reopen()` to test what
  survives a restart. After confirmed delivery and recovery, expect one
  submission and one stored receipt.

For a fix, confirm the named test ran and failed for the expected reason
on the base, then passed after the change. In review, vary the event order
that the patch assumes. Follow the [testing policy](testing.md#proportionate-verification)
for broader checks and identify any native or live-provider behavior the
fixture leaves unverified.

## Write current Swift

Most Swift you have seen predates Swift 6 and these SDKs, so check that each
API you reach for is the current one.

| Use                                                                     | Instead of                                                                    |
| ----------------------------------------------------------------------- | ----------------------------------------------------------------------------- |
| The `async` variant of an API                                           | Its completion-handler variant                                                |
| `@Observable` classes                                                   | `ObservableObject` and `@Published`                                           |
| `@MainActor` and `Task { @MainActor in … }`                             | `DispatchQueue.main.async`                                                    |
| `Task.sleep(for: .seconds(1))`                                          | `Task.sleep(nanoseconds:)`                                                    |
| `replacing(_:with:)`                                                    | `replacingOccurrences(of:with:)`                                              |
| `URL.documentsDirectory` and `appending(path:)`                         | `FileManager` directory lookups and `appendingPathComponent`                  |
| `date.formatted(…)`, `count.formatted(.number)`, `Text(value, format:)` | `DateFormatter`, `NumberFormatter` and `String(format:)` for text people read |
| `Date(text, strategy: .iso8601)`                                        | `ISO8601DateFormatter`                                                        |

- **Observation:** shared state is an `@Observable` class. In a target without
  main-actor default isolation, mark the class `@MainActor` as well, as
  `DraftSession` does.
- **Dispatch queues:** keep a `DispatchQueue` only where an API takes one, such as
  Network framework connections, or to serialize blocking work off the
  cooperative pool, as `PrivateInboxStore` does.
- **Wire formats:** hex, percent-encoding and RFC 5322 dates keep
  `String(format:)` and the POSIX `DateFormatter`. `FormatStyle` is for values
  people read.
- **Replacing text:** `replacing(_:with:)` compares whole characters, so it skips a
  quote or bracket that a combining mark follows. Where the result must not
  contain the text, as when escaping markup, use `replacing(scalar:with:)` from
  `MailDomain`.
- **Text filters:** match text a person types with `localizedStandardContains(_:)`,
  unless the engine's search defines the matching.
- **Failure:** handle a missing value with `guard let`, `if let` or `??`, and
  handle each thrown error. Malformed input, such as a bridge value or a provider
  response, is a failure the caller handles. Reserve `!` and `try!` for a
  programmer error, such as a URL literal. Tests use `#require`.
- **Waiting in tests:** await a stream, continuation or task, or poll with
  `waitUntil`, which ends the test at a deadline. A fixed sleep only proves that
  nothing changes, and a comment says so.
  Wait for a request counter with `>=`, because a retry can pass an exact value between two checks,
  and then check the exact count.
  In `MailClientTests`, limit a test that could hang with `.hangLimit`, not a
  shorter time limit: its clock also counts the tests that run beside it. A full
  run and the filtered script both cap those with
  `--experimental-maximum-parallelization-width 12`. Make
  sure that no slower app timer can pass the test within that limit.
  Run a child process with the helpers in
  [`ChildProcess.swift`](../../native/mail-client/Tests/MailClientTests/ChildProcess.swift),
  never `waitUntilExit()`, which can wait forever after the child exited.
  The helpers allow up to 24 Node workers across runs sharing a temporary
  directory. After opening an Outlook fixture, use `defer { await store.close() }`
  so the worker releases its slot before the test ends, even on failure.
  If you see `tooManyNodeWorkers`, first wait for any direct `swift test` runs
  to finish. They can hold slots without taking the native build lock. Then
  use the filtered script below or wrap a width-limited run with
  `zsh scripts/with-native-build-lock.zsh`.
- **Dependencies:** a new Swift package needs the owner's approval. The vault's
  dependencies are pinned and checked by `scripts/private-inbox-pins.test.mjs`.

Write SwiftUI views by the [SwiftUI conventions](swiftui.md).

## Warnings fail the build

All three packages treat every warning as an error (`treatAllWarnings` in each
manifest), and so do the pilot app targets (`SWIFT_TREAT_WARNINGS_AS_ERRORS`).
Fix the cause.

Demote a diagnostic group only on one function with `@diagnose` or in one
target's `swiftSettings`, and only for one of two reasons: the compiler reports
a false positive, or the code deliberately keeps an API. Add a comment naming
the reason. `PrivateInbox`
keeps `DeprecatedDeclaration` as a warning for one deprecated iOS call. One
`MailClientTests` helper ignores it with `@diagnose`, because package tests run
without an app and so have no scene for `UIWindow(windowScene:)`. Add no new
deprecated calls.

## Follow the Google Swift Style Guide

Write Swift by the [Google Swift Style Guide](https://google.github.io/swift/).
swift-format applies its layout. Its other rules that matter most here:

- **Naming:** follow the
  [Swift API Design Guidelines](https://www.swift.org/documentation/api-design-guidelines/).
  Hide details with access control, not an underscore prefix.
- **Control flow:** exit early with `guard`. Move a loop body's only `if` into
  `for … where`. Write `case .labeled(let label, let value)`, not
  `case let .labeled(label, value)`.
- **Types:** nest a helper type in the type it serves, such as `Parser.Error`,
  and use a caseless `enum` as a namespace. Return an optional for a single
  obvious failure, never a sentinel such as `-1`, and throw an error enum when
  there are several.
- **Operators:** define no new operators, and overload existing ones only with
  the standard library's meaning.
- **Comments:** write `//` and `///`, never `/* */`. A doc comment starts with
  a one-sentence summary that ends with a period.

The guide is looser than this repository in two places. Force unwraps and
`try!` need a reason here even in tests ([Failure](#write-current-swift)), and a
file may hold several small related types.

## Keep builds fast

Give the type checker less to infer, as
[Apple's build efficiency practices](https://developer.apple.com/documentation/xcode/improving-build-efficiency-with-good-coding-practices)
describe:

- **Annotate types** when a property or constant is initialized from a closure,
  a `reduce` or a long chain: `var total: Double = values.reduce(1) { … }`.
- **Split long expressions** that mix literals, optionals, operators and nested
  ternaries into named constants or `if let`. When the compiler is "unable to
  type-check this expression in reasonable time", split it; do not add casts.
- **Type callbacks and delegates** with a protocol or concrete type, never
  `AnyObject` or `Any`, so the compiler does not search every type for the
  method.
- **Expose little to Objective-C:** keep declarations `private` where you can,
  and mark `@objc` only what the React Native bridge calls. Objective-C files
  import a framework's headers by framework name, as in
  `#import <React/RCTBridgeModule.h>`, so the compiler reuses its module map.

To find slow code, build with
`-Xswiftc -Xfrontend -Xswiftc -warn-long-function-bodies=100` and
`-Xswiftc -Xfrontend -Xswiftc -warn-long-expression-type-checking=100`, then
fix the functions and expressions it names. Warnings fail the build, so the
build stops at the first ones. CI does not enforce these limits because the
times vary by machine.

## Format and lint

Both run from the repository root, and CI fails on any finding.

- **swift-format** owns layout: 100 columns and two-space indents
  ([`.swift-format`](../../.swift-format)). It ships with Xcode, so it needs
  nothing installed. `mise exec -- bun run format:swift:fix` formats every
  tracked Swift file and `mise exec -- bun run format:swift` checks them. Both
  list files with `git ls-files`, because `--recursive` also formats `.build`,
  Pods and `node_modules`.
- **SwiftLint** ([`.swiftlint.yml`](../../.swiftlint.yml)) checks correctness
  and idioms, and its custom rules flag the replaced APIs in the table above
  and in the SwiftUI conventions. Run `mise exec -- bun run lint:swift`.
  `mise exec -- swiftlint --fix` corrects the rules it can; review what it
  changed.
- **Fix the code:** disable a rule only on one line, with
  `// swiftlint:disable:next <rule>`, where the code is right as written, such
  as a cast to a CoreFoundation type. The comment above it says why.
- **New rules:** enable a rule only if it can tell right code from wrong
  without types. `empty_count`, for one, flags `XCUIElementQuery.count`, which
  has no `isEmpty`. Leave layout to swift-format.

## Build and test fast

Run from the repository root and wrap each command in
`zsh scripts/with-native-build-lock.zsh`.

- **Fresh worktree:** Install the [workspace dependencies](../../README.md#local-development)
  first. Some Swift tests run the maintained mail engine with Node.
  `native/mail-client` resolves from the vault's lockfile.
  Copy it first with `cp native/private-inbox/Package.resolved native/mail-client/`
  or generate the pilot project. Without it, `--force-resolved-versions` fails.
- **Compile check:** `swift build --package-path <package> --build-tests --force-resolved-versions`
- **One mail-client test:** `mise exec -- zsh scripts/test-mail-client.zsh <filter>`.
  It takes the build lock itself. The filter is a regular expression, as in
  `swift test --filter`. After Swift's own output it lists the tests that ran and,
  under `Skipped …, not evidence`, those that were skipped or cancelled. It exits
  nonzero when a build or test fails, and when no Swift Testing case ran. It does
  not count XCTest cases, which this package has none of.
- **One test in another package:** `swift test --package-path <package> --force-resolved-versions --filter <name>`.
  This exits 0 even when it prints `No matching test cases were run` or skips every
  match, so look for a line saying that the named test passed.
- **iOS-only code:** `swift build` compiles for macOS only. Code under
  `#if os(iOS)` and iOS deprecations reach the compiler only in an iOS build:
  - App code: the `UnwiredMobile` build from the
    [pilot commands](../architecture/swift-client-architecture.md#build-the-pilot).
  - `native/mail-client`, `native/message-editor` and their tests: `zsh scripts/build-ios-package-tests.zsh`.
    CI compiles these tests for iOS but runs them only on macOS. To run them on
    a simulator, use this from the package directory, with the scheme
    `MailClient-Package` or `MessageEditor-Package`:
    `zsh ../../scripts/with-native-build-lock.zsh xcodebuild test -scheme <scheme> -destination 'platform=iOS Simulator,id=<udid>' -derivedDataPath <temporary folder> -onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=NO`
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

For macOS, use `--sdk macosx` and `arm64e-apple-macos.swiftinterface`. When
the Xcode MCP server is connected, its `DocumentationSearch` tool also answers
this.
