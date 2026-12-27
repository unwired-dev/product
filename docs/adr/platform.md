# Clients, workspace and backend

- [ADR 0081: Port the Apple clients to one Swift engine](#adr-0081-port-the-apple-clients-to-one-swift-engine)
- [ADR 0082: Separate Swift mail policy from vault operations](#adr-0082-separate-swift-mail-policy-from-vault-operations)
- [ADR 0059: Replace the client for a shared cross-platform product](#adr-0059-replace-the-client-for-a-shared-cross-platform-product)
- [ADR 0064: Isolate mobile and macOS native dependencies](#adr-0064-isolate-mobile-and-macos-native-dependencies)
- [ADR 0003: TypeScript, Effect, and Convex backend](#adr-0003-typescript-effect-and-convex-backend)
- [ADR 0065: Scope Effect adoption](#adr-0065-scope-effect-adoption)
- [ADR 0004: SwiftData for local persistence](#adr-0004-swiftdata-for-local-persistence)

## ADR 0081: Port the Apple clients to one Swift engine

**Accepted — 2026-12-15.** The [owner approved the full port](https://github.com/unwired-dev/product/issues/4318#issuecomment-7733505143).
This supersedes the host and shared TypeScript engine choice in
[ADR 0059](#adr-0059-replace-the-client-for-a-shared-cross-platform-product)
for the replacement. Build one Swift engine with a shared iPhone and iPad
target and a separate Mac target. Start from the maintained behavior, tests
and encrypted stores. The retired Swift prototype stays retired.

The [extended pilot](https://github.com/unwired-dev/product/issues/4318#issuecomment-7733500546)
showed faster cached switches and lower app memory across the reference
hardware. One engine can serve both Apple hosts without a React bridge.
We give up direct reuse of the TypeScript engine on Android and Windows and
must carry safety fixes and comparison tests on both paths during migration.
No platform met the full performance budget. Synthetic Send evidence covers
only Mac. Launch scope, privacy, recovery, delivery and distribution rules stand.

Expo and React Native macOS remain the release and rollback path until
[qualification](https://github.com/unwired-dev/product/issues/4293) and
[owner acceptance of rollout](https://github.com/unwired-dev/product/issues/4294).
Allow one writer per installation. Prove [upgrade and rollback](https://github.com/unwired-dev/product/issues/4292)
over the latest durable state before switching. This decision authorizes
neither deployment nor fallback deletion. [Retirement](https://github.com/unwired-dev/product/issues/4295)
also requires the [last-consumer audit](https://github.com/unwired-dev/product/issues/4300)
and equivalent coverage for every remaining risk.

## ADR 0082: Separate Swift mail policy from vault operations

**Accepted — 2026-12-15.** For the [Swift port](#adr-0081-port-the-apple-clients-to-one-swift-engine),
this supersedes [ADR 0067](0067-keep-native-code-to-a-minimal-vault.md)'s
minimal-native rule and assignment of orchestration to TypeScript, including
IMAP synchronization and Outbox policy. Both maintained clients keep that
split while they serve release and rollback.

Share registration, Private Sync, provider, Draft and delivery decisions in
`MailEngine` so windows cannot start competing workflows. It calls scoped
capabilities in `MailDomain`. Only `AppleAdapters` among the client libraries
imports the existing `PrivateInbox` vault. The vault retains key and credential
custody, encrypted storage, verified transport and authenticated operations.
It must store issued secrets durably before acknowledging success. Expose
neither raw keys nor credentials to the engine, views or diagnostics.
Keep bridge restrictions and transient input exceptions unchanged.

This requires typed adapters and signed integration tests even though both
sides use Swift. It keeps privileged access narrow and preserves end-to-end
encryption and the existing limits on what Convex can read.

## ADR 0059: Replace the client for a shared cross-platform product

**Partly superseded by [ADR 0081](#adr-0081-port-the-apple-clients-to-one-swift-engine).**
The original stack still governs both maintained clients.

Use Expo for iPhone and iPad and a separate React Native macOS host. Share
TypeScript application logic instead of wrapping the Swift prototype. This keeps
Android and Windows possible without committing to them at launch. Native
integration stays within [ADR 0067](0067-keep-native-code-to-a-minimal-vault.md).

Keep Convex, not Apple-only identity assumptions. Sign-in alone grants neither
mailbox access nor decryption keys. Keep provider credentials on each device,
Product Sync end-to-end encrypted and mail unreadable by the backend. The
prototype could start over with fresh data; that exception does not waive
production recovery or the Draft migration in [ADR 0074](drafts.md#adr-0074-use-provider-hosted-drafts-for-cross-client-editing).

Target iOS, iPadOS and macOS 27 or later. Mac menus, shortcuts, multiple windows,
background operation and automated testing are host requirements. Unavailable
native checks are deferred, not passed or waived for release.

Closing the last Mac window leaves the app running and synchronizing. Explicit
Quit stops synchronization and queued delivery until the app reopens. A separate
background helper is deferred. iPhone and iPad background execution remains best
effort, consistent with device-local provider credentials.

Distribute beta builds through TestFlight, then release through the App Store on
iPhone/iPad and the Mac App Store. Defer direct Mac distribution and its separate
update pipeline. The native Mac host needs its own archive and submission path.

Every launch provider requires a content-free atomic Convex claim before
submission to coordinate competing attempts to send the same Draft.
There is no separate Convex-outage mode or alternate sending path in the first
release; ordinary unsuccessful operations remain queued or report their error.

[ADR 0069](0069-expand-the-apple-launch-to-power-user-mail.md) replaces the Gmail-only plan, fixed cache limit and deferral of
Profiles and Mail Rules. See [ADR 0061](accounts.md#adr-0061-separate-product-identity-from-registration-mailbox-authorization) for sign-in and provider choice,
[ADR 0062](outbox.md#adr-0062-keep-queued-delivery-on-its-originating-device) for queued delivery, [ADR 0063](notifications.md#adr-0063-notify-for-new-inbox-mail-without-categorization) for alerts and [ADR 0077](0077-remove-friction-that-privacy-does-not-require.md) for
later defaults. The [launch specification](../product/power-user-launch.md)
owns feature scope, including Drafts, invitations and Microsoft sends.
Core mail must work without AI. [ADR 0068](assistance.md#adr-0068-allow-device-local-background-message-summaries), [ADR 0072](0072-allow-reviewed-post-launch-mail-commitments.md) and [ADR 0075](assistance.md#adr-0075-prefer-private-cloud-compute-for-separately-authorized-mail-assistance)
define the narrow exceptions to explicitly invoked on-device assistance.

## ADR 0064: Isolate mobile and macOS native dependencies

### Swift client dependency amendment — 2026-12-15

For [ADR 0081](#adr-0081-port-the-apple-clients-to-one-swift-engine), share
Swift package targets instead of requiring workspace packages and separate
React views. The [import graph](../architecture/swift-client-architecture.md#allowed-direct-imports)
allows shared `MailPresentation` views and models and bounded conversion in
`MailContent`. Keep platform lifecycle and service assembly in the app targets,
AppKit in charge of Mac windows and `MailScenarios` out of distribution.
Check both archives independently. The Bun workspace, lockfile, renderer
isolation and build checks below still apply to their existing consumers.

### Maintained clients

Use one root Bun workspace and lockfile, replacing independent installs.
The default catalog owns shared tooling and Effect; `catalogs.mobile` and
`catalogs.macos` pin separate supported renderer and native dependency lines.
The hosts require different versions. Do not force a common renderer or treat
catalogs as runtime isolation. Check production Metro bundle inventory and native
autolinking for each host, including Mac CI.

Peer dependency ranges are not enforced (amended 2026-12-27). Bun installs
mismatched peers without a warning and has no equivalent of pnpm's strict peer
check. `expo install --check` covers the versions Expo recommends for the mobile
host, and the bundle checks cover the inventory above; other mismatches can pass.
Check peer ranges by hand when upgrading dependencies.

Share application logic through `workspace:*` packages without React, React
Native, Expo or native-module imports. Each host owns its React views and platform
adapters. Sharing React UI can be reconsidered when both host graphs demonstrate
compatibility; it is not a prerequisite for the rewrite.

Keep AppKit in charge of Mac windows, menu commands, focused-window routing, and
application lifetime. Windows have stable identities and independent selection;
closing the last window keeps the application running, while Quit terminates it.
Native storage owns device-local Keychain policy and database encryption keys.
The shared application code must not coordinate database-key generation or receive
database encryption keys merely to open storage. Qualify the concrete native
storage implementation separately before treating its privacy properties as proven.

This trades duplicate host view code and separate native build setup for smaller
upgrade and compatibility boundaries. It preserves reusable mail behavior and
future Android/Windows options without forcing either current host onto the
other's renderer line.

The [mock Inbox evidence](../qualification/expo-react-native-client.md) covers
only the hosts and checks actually run, not full-product or provider readiness.

## ADR 0003: TypeScript, Effect, and Convex backend

The backend will use TypeScript with Effect for explicit error, dependency, and async workflow handling, and Convex for the backend database and server functions. Convex is a good fit for product account data, encrypted sync blobs, device records, minimal push metadata, webhook handling, and operational state, but it must not become a mailbox sync engine or store backend-readable mail content, categories, classifications, provider tokens, or message bodies.

## ADR 0065: Scope Effect adoption

### Swift client validation amendment — 2026-12-15

The [Swift engine](#adr-0082-separate-swift-mail-policy-from-vault-operations)
uses typed operations and failures in place of client Effect programs.
Validate untrusted input at each boundary, including bounds, discriminants
and ownership. Decoding alone is insufficient. Run shared valid and invalid
fixtures through both codecs to catch drift. Keep the TypeScript contracts,
maintained client rules and [Convex backend](#adr-0003-typescript-effect-and-convex-backend)
unchanged.

### TypeScript scope

[ADR 0003](#adr-0003-typescript-effect-and-convex-backend) chose TypeScript with Effect
for explicit error, dependency, and async workflow handling, but did not define
where Effect applies. By 2026-10-01, only the shared mail core used it. The
Convex backend parsed provider responses and request bodies with hand-rolled
guards, and stores discarded failure causes.

Use Effect where its guarantees matter:

- Decode every untrusted boundary with `Schema`: native bridge results, HTTP
  bodies, provider responses, tokens, persisted JSON, and configuration selectors.
- Write shared application logic in `packages/mail-core` as Effect programs behind
  framework-independent stores, so hosts stay plain React.
- Run Convex actions that call external services as Effect programs, with tagged
  retryable and terminal errors.

Convex queries and mutations stay on Convex validators and plain TypeScript. They
are deterministic transactions, and Convex already supplies their argument
validation and atomicity. The legacy mail test harness keeps no package
dependencies until cutover retires it.

[Effect conventions](../agents/effect.md) define the patterns. Shared lint policy
enforces them. Each exemption names the issue that removes it.

### Declarative wire schemas in contracts

The #1049 review decision panel selected permitting `effect/Schema` in
`packages/contracts` solely for declarative wire validators and inferred types.
Keep those schemas in dedicated entry points, separate from Convex validators;
contracts still owns no application logic, services, transports or Effect execution.
The client and receiver share one payload inventory instead of duplicating it in
mail-core and Convex. No product requirement or other dependency boundary changed.

Consequences: runtime consumers of the schema entry point include `effect/Schema`;
type-only imports from the reporting types entry point are erased and add no
runtime dependency. Keep the reporting types inferred from the canonical schemas
so callers cannot use a second, weaker payload inventory. Other contracts entry
points retain their existing dependencies. The decision record is linked from
[issue #1049](https://github.com/unwired-dev/product/issues/1049#issuecomment-6252212464).

Privacy and security: the receiver decodes with these schemas and rejects excess
fields before projecting reports for PostHog. Changes to admitted fields, literals
or bounds require privacy review because they can widen the outgoing inventory.
The native projection and receiver projection remain independent enforcement
boundaries; schema admission does not authorize forwarding unchecked input.

## ADR 0004: SwiftData for local persistence

**Retired.** The Swift prototype used SwiftData for native persistence.
[ADR 0059](#adr-0059-replace-the-client-for-a-shared-cross-platform-product) superseded that choice. Its storage and performance evidence does
not qualify a different host or require SwiftData in a future client.
