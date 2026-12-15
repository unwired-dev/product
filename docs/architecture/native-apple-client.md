# Native Apple client migration specification

**Proposal · 14 December 2026 · Pilot approved.** Build one Swift
mail engine for two application targets: iPhone and iPad together, and Mac.
Keep Convex, the encrypted stores and the provider transports. Replace React
Native, Expo and the TypeScript application runtime, not the service or the
product design. Start from the maintained clients, their tests and the current
`native/` sources only.

The [owner decision and parity ledger](https://github.com/unwired-dev/product/issues/4267#issuecomment-7694298598)
authorize a three-week pilot against the maintained clients at
[`420990da9`](https://github.com/unwired-dev/product/commit/420990da93c9261fb480783835b9135941f4dffc).
Compare cached mailbox navigation on matched Release builds. The [#4274 decision](https://github.com/unwired-dev/product/issues/4274)
authorized only a bounded extension for synthetic Send, a matched Mac comparison
and a [reader estimate](../research/native-message-processing.md#reader-parity-estimate).
Physical-device measurements and owner approval remain with
[#4318](https://github.com/unwired-dev/product/issues/4318). The pilot must demonstrate safe
data access, a measurable benefit and a credible route to parity.

## Scope and approval

- Match the behavior actually implemented in [mobile](../../apps/mobile/src),
  [Mac](../../apps/macos/src) and [mail-core](../../packages/mail-core/src).
  Include failure, offline and recovery paths, not just successful screens.
  Preserve the [approved design](../../DESIGN.md), accessibility, languages,
  shortcuts and iOS, iPadOS and macOS 27 deployment floors.
- The [launch specification](../product/power-user-launch.md) and
  [#844](https://github.com/unwired-dev/product/issues/844) still own launch
  scope. Parity is neither launch completion nor evidence that a provider is
  qualified. Track new requirements separately; do not silently implement or
  drop them in a port. In particular, preserve [current Drafts](../drafts.md)
  until the [provider-hosted migration](../adr/drafts.md#adr-0074-use-provider-hosted-drafts-for-cross-client-editing)
  is independently ready. Do not combine two data migrations.
- Before switching the maintained stack, obtain owner approval for a successor
  to [ADR 0059](../adr/platform.md#adr-0059-replace-the-client-for-a-shared-cross-platform-product)
  and [ADR 0067](../adr/0067-keep-native-code-to-a-minimal-vault.md). Amend the
  client portions of [ADR 0064](../adr/platform.md#adr-0064-isolate-mobile-and-macos-native-dependencies)
  and [ADR 0065](../adr/platform.md#adr-0065-scope-effect-adoption). Keep the backend's
  TypeScript and Effect rules. This choice gives up a shared TypeScript client
  engine for future Android and Windows work; neither client is in this estimate.
- No new backend access to readable mail, no change to identity or trust, no new
  analytics, no storage reset and no claim that Swift alone improves performance.
  This document does not approve dependencies or supersede any ADR.

## Architecture and dependency direction

The [Swift client architecture](swift-client-architecture.md) details the
source layout, allowed imports, feature folders and application interfaces.

Start with one Xcode project, two app targets, the existing `PrivateInbox`
package and one new local Swift package. The following are **targets**, not
separate repositories. Only the app entry points construct concrete services.
An arrow means “imports”; no reverse imports or global service registry.

```text
iOS app / Mac app  →  MailPresentation, MailEngine, AppleAdapters, MailDomain
MailPresentation   →  MailEngine, MailDomain
MailEngine         →  MailContent, MailDomain
MailContent        →  MailDomain
AppleAdapters      →  PrivateInbox, MailDomain
MailScenarios      →  MailDomain    (test builds only)
```

| Target             | Owns                                                                                                                                                     | Must not own                                                     |
| ------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------- |
| `MailDomain`       | Typed account, Profile, connection, folder, Thread and message identities; immutable snapshots, commands, failures and the capabilities the engine calls | Views, credentials, SDK objects or a generic request API         |
| `MailContent`      | Pure bounded parsing, semantic documents, sanitization, safe link projection, invitation parsing and outgoing MIME                                       | Network, WebKit, file access or sending                          |
| `PrivateInbox`     | Existing vault, encrypted files, revisions, credentialed requests, provider sessions and verified asset reads                                            | Navigation or provider synchronization policy                    |
| `AppleAdapters`    | Translate between narrow Swift capabilities and the vault, system APIs and SDKs; deliver cancellation and callbacks once                                 | Deciding whether to retry a send or publish a page               |
| `MailEngine`       | Account lifecycle, Private Sync, provider readers, Inbox store, search, actions, Drafts, Outbox and notification decisions                               | UI frameworks, React, SDK instances, raw tokens or key bytes     |
| `MailPresentation` | Shared observable screen models, formatting, commands, design tokens and reusable SwiftUI views                                                          | Durable queues, global selection or direct provider calls        |
| App targets        | Scene and window lifecycle, platform navigation, permissions, menus, editor and reader hosts, background entry points                                    | A second mail engine or separate copies of synchronization logic |
| `MailScenarios`    | Deterministic clock, synthetic accounts, provider transcripts and failure injection for tests                                                            | Any link into a distribution build                               |

Keep identity, provider sync, search and delivery as internal features of
`MailEngine` initially. Split a target only if a dependency must be isolated or
a distinct consumer needs it. Require a build check for the import graph and a
release archive check for test fixtures, mock routes and unwanted runtimes.

For example, the Inbox subscribes to snapshots for a Profile and mailbox, then
submits an Archive command with scoped message IDs. The engine validates the
selection, saves the queued change through a storage capability, publishes the
new revision and schedules a provider write. The view receives an Undo handle,
not an HTTP response. The same command handles a swipe, a Mac shortcut or an
authorized notification action; no view has to stay alive to finish it.

### Runtime ownership

1. **Process:** create one application coordinator and a single delivery executor.
   Route app activation, push wakes, background refresh and user refresh into the
   same scheduler. On Mac, closing the last window must not terminate account
   work; Quit ends it. A view disappearing cancels its interest, not a queued send.
2. **Product Account:** own the active trust state, key epoch, Profile assignments,
   shared read budget, Private Sync and Draft/Outbox writer. On removal or sign-out,
   invalidate the session generation before cancelling work and retiring views.
   Recheck ownership after suspension and before writes or publication.
3. **Mailbox Connection:** serialize checkpoint advancement and durable action
   intake per connection. Share identical body loads and bound concurrency across
   connections. Yield backfill to interactive work. A lost revision race requires
   a fresh read and rebase or restart, not last-write-wins. An actor alone cannot
   protect a transaction across `await` or across processes.
4. **Scene/window:** a main-actor model owns navigation, Profile scope, selection,
   query and focus. It observes versioned snapshots and submits typed commands.
   Opening a second window shares mail state, not selection. A stale or unknown
   Profile cannot fall back to another Profile's mail.

Use Swift value types and enums for state, structured tasks for bounded work,
actors for mutable ownership, and [Observation](https://developer.apple.com/documentation/observation)
for presentation. Keep parsing, search, encryption and file work off the UI
thread. Coalesce obsolete snapshots, never durable commands. Every operation
must settle as success, cancellation, a recoverable failure, a terminal failure
or an explicitly uncertain outcome. Preserve deadlines and cancellation through
the underlying transport, not just the calling view.

## Modules to use and code to write

### Keep and extract first

The [Swift manifest](../../native/private-inbox/Package.swift) pins SwiftMail,
swift-log and Sentry Cocoa. GoogleSignIn is separately wired by the
[Expo plugin](../../apps/mobile/plugins/private-inbox.cjs) and
[Mac Podfile](../../apps/macos/macos/Podfile). Both hosts compile shared Swift
sources into their targets today. Importing the package alone does not expose
all of those internal types or include the [bridge](../../native/private-inbox/bridge).

| Use                                                                                                                                                         | Work we own                                                                                                                                                                                                                                                                                                                                                                           |
| ----------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Security, CryptoKit, existing `DeviceKeychain`, `ProductSyncKeys`, `ProductSyncRecovery` and `PrivateInboxStore`                                            | Expose purpose-specific, typed operations. Keep raw key access, file protection, backup exclusion, locking, atomic replacement and compare-and-set inside the vault. No new cryptography, SwiftData conversion or plaintext search database.                                                                                                                                          |
| [GoogleSignIn](https://developers.google.com/identity/sign-in/ios/start-integrating), AuthenticationServices and the existing Apple and Microsoft providers | Extract consent, callback handling, PKCE and credential refresh. Keep GoogleSignIn at the host's 10.0.0 baseline; verify SwiftPM resolution, signing and redirects on both targets before removing its Pod integration.                                                                                                                                                               |
| URLSession, `GmailTransport`, Graph transport and `BackendHTTP`                                                                                             | Retain bounded authenticated transport. Port provider request planning, validated response decoding and recovery. No Gmail SDK, Graph SDK, second token cache or new networking framework is needed for parity.                                                                                                                                                                       |
| SwiftMail 1.18.0 and swift-log at the pinned revisions                                                                                                      | Keep [IMAP sessions](../../native/private-inbox/Sources/PrivateInbox/ImapSessions.swift) and [SMTP submission](../../native/private-inbox/Sources/PrivateInbox/SmtpMailbox.swift), verified TLS and suppressed protocol logging. Implement capability and folder policy, checkpoints, IDLE scheduling, Sent filing and uncertain-result handling. Do not write an IMAP or SMTP stack. |
| Existing Convex deployment and [HTTP API](https://docs.convex.dev/http-api/)                                                                                | Extract function calls and separate site routes from [UnwiredRegistration](../../native/private-inbox/bridge/UnwiredRegistration.swift). Keep credentials attached inside native custody. No new Convex client SDK or backend rewrite.                                                                                                                                                |
| Existing disconnected Sentry Cocoa collector                                                                                                                | Preserve [opt-in reporting](telemetry.md), allowed fields, revocation and deletion. Do not enable SDK uploads. Replace JS-specific diagnostics only with separately validated native equivalents.                                                                                                                                                                                     |

First move SDK-bound presenters and callbacks out of React event emitters.
Keep secret-bearing implementations with the vault or inside its privileged
adapter, not in presentation. Add a narrow public facade to `PrivateInbox`;
do not make `RegistrationStore`, arbitrary URL access or `[String: Any]` public.
Have the existing bridge call the same implementation until the host is retired.
Each executable links one copy of the Swift sources, never both a package and
the same copied files.

### Build once in Swift

| Capability             | Behavior to port and evidence to preserve                                                                                                                                                                                                                                                                                                                                                      |
| ---------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Account and trust      | [Registration](../../packages/mail-core/src/registration-flow.ts), resumable linking, mailbox consent, enrollment, recovery, revocation and [sealed rotations](private-product-sync.md). Product Sign-In does not grant mailbox access or later-device admission. Never merge by email or initialize new keys to repair an existing account.                                                   |
| Provider readers       | [Gmail](gmail-inbox.md): history, backfill, expiry and label incarnations. [Graph](microsoft-mail.md): folder deltas, link expiry, moves and Sent Items. [IMAP](imap-mailboxes.md): folder roles, UIDVALIDITY plus UID, bounded searches and checkpoint resets. Share orchestration, not a universal cursor or assumed provider capabilities.                                                  |
| Local mail and actions | Port the [Inbox store](../../packages/mail-core/src/inbox-store.ts) and [IMAP store](../../packages/mail-core/src/imap-inbox.ts): threads, encrypted metadata segments, bounded bodies, offline coverage, saved searches, pins, blocked senders, bulk actions and undo. Commit an intent before showing it as durable; reject a recreated target rather than redirecting an old action.        |
| Message processing     | Use the [parser assessment](../research/native-message-processing.md). Trial Lexbor behind a bounded adapter for HTML and CSS syntax, not as the security policy. Port the sanitizer, repeated-header-aware MIME handling, charset behavior, remote-content consent and attachment restrictions. Do not ship the candidate until its corpus, fuzz, memory, licensing and platform checks pass. |
| Compose and deliver    | Port [semantic documents](../../packages/mail-core/src/semantic-document.ts), autosave, signatures, templates, recipients, replies, asset ownership, Draft conflicts, invitations, reminders, unsubscribe and the [Outbox](outbox.md). Freeze outgoing content before handoff. Preserve provider-specific reconciliation and separate SMTP acceptance from saving its Sent copy.               |
| Sync and notifications | Implement compare-and-set merges, conflict handling and arrival detection from [committed provider changes](new-mail-notifications.md). Do not notify on initial listing, backfill or replay. Resolve notification actions against the current account and connection generation.                                                                                                              |

Use [`createHost`](../../packages/mail-core/src/host.ts) as the inventory of
operations, not as a Swift API to replicate. For each crossing, record the caller,
input, validated response, allowed credential, retry rule and owner of durable
state. Some wire shapes live in [contracts](../../packages/contracts/src), others
in the [Convex functions](../../packages/convex/convex) and client decoders. Use
typed Swift codecs with explicit bounds, discriminant and ownership checks;
`Codable` alone is not validation. Run shared synthetic valid and invalid payloads
through both decoders in CI. Generate models only where a canonical schema can
represent the full contract. Do not maintain a second handwritten backend schema.

### Use Apple UI and system services

- Share SwiftUI controls and screen models. Use [UIKit integration](https://developer.apple.com/documentation/swiftui/uikit-integration)
  for phone navigation, iPad split views, keyboard and focus where SwiftUI falls
  short. Use [AppKit integration](https://developer.apple.com/documentation/swiftui/appkit-integration)
  for Mac windows, responder commands, menus, drag and drop, printing and settings.
  Retain the [Mac lifecycle contract](macos-client.md). Do not add a third-party
  navigation, state-management or dependency-injection framework initially.
- **Reader:** use an isolated WKWebView with [content JavaScript disabled](https://developer.apple.com/documentation/webkit/wkwebpagepreferences/allowscontentjavascript),
  no editor bridge and no uncontrolled resource or navigation requests. Load
  only app-produced sanitized markup. Fetch approved images through the existing
  restricted loader. Preserve layout, scroll anchoring and plain-text fallback.
- **Editor:** keep native recipients, subject, toolbar, attachments and actions.
  Match the current production body with native text controls unless and until
  [ADR 0080](../adr/0080-edit-the-draft-body-in-the-tiptap-page.md) permits the
  bundled Tiptap page. Preserve the [editor boundary](draft-editor-evaluation.md#page-and-conversion-boundary):
  use a separate, nonpersistent, cache-free WebKit instance with no network,
  external navigation or new windows. Validate the message protocol, revision
  and active Draft without exposing keys, account identifiers or other Drafts.
  Before Close, Save or Send reads the Draft, freeze editing and native controls
  and await an ordered acknowledgement of the final document. Refusal restores
  editing; page termination cancels the pending operation. Never send stale
  content or editor HTML. [The page](../../packages/draft-editor/src) imports `mail-core` helpers:
  isolate those pure document dependencies before retiring the TypeScript engine.
  This is not a zero-JavaScript requirement or approval for a new rich-text engine.
- Replace Expo task hooks with [BackgroundTasks](https://developer.apple.com/documentation/backgroundtasks)
  on mobile, existing APNs handling and UserNotifications. Treat execution as
  best effort; persist progress before expiration. Keep Mac process work separate
  from window lifetime. Use Contacts, PhotosUI, file pickers, UniformTypeIdentifiers
  and Quick Look through scoped adapters; request permissions only when needed.
- Keep Foundation Models, Natural Language and [Translation](message-translation.md)
  behind availability and consent checks. Cancel stale work; do not introduce a
  network fallback. Reuse [localization catalogs](localization.md) and theme
  values; validate interpolation, plurals, locale changes and fallback before
  replacing i18next. Keep app-specific labels out of the engine.

## Correctness at the handoff

**Read and refresh.** Open the scoped encrypted snapshot first. Present cached
mail while fetching a bounded page. Validate its provider identity and generation,
merge pending local actions, then commit messages and the checkpoint together.
Publish only that committed revision and its eligible arrivals. A crash before
commit replays the page; a crash after commit must not create duplicate arrivals.

**Ordinary Send.** Atomically replace the Draft with its immutable Outbox entry
and retained asset references. Honor Undo. For cache-only access, require verified
mailbox access before claiming, checking Sent for an unknown outcome or filing
an accepted Sent copy. Completing a verification request is not proof of access.
Acquire the opaque delivery claim on the originating device. A lost claim reply
retries the same claim, not Send. Persist the confirmed claim and handoff state
before submission. After claiming, freshly verify device trust and mailbox
authorization at provider handoff. If either check fails, do not submit. Follow
the [delivery rules](../outbox.md#delivery-rules). After an interrupted handoff,
reconcile with the provider; missing or ambiguous evidence means unknown, not
permission to retry. If acceptance is known and persistence fails, retry recording
the result only. Preserve the [claim-specific credential exception](../adr/outbox.md#adr-0062-keep-queued-delivery-on-its-originating-device).
[Scheduled Send](../adr/outbox.md#adr-0076-deliver-scheduled-sends-from-any-trusted-device-or-the-provider)
has a separate ownership rule; do not generalize the ordinary queue to it.

**Upgrade and rollback.** Test separate installations with isolated synthetic
stores first. For an in-place upgrade preserve bundle and signing identity,
entitlements, Keychain access, deployment, file paths, authenticated contexts,
opaque IDs, revisions and serialized payloads. Validate an upgrade over a seeded
build signed for the same test identity. Never export real credentials or copy
production data into a test installation.

Select one runtime for the installation before opening a writable store or
registering workers. Stop all previous writers and background triggers before
transfer. A comparison run uses isolated fixtures with submission, reporting,
notifications and real provider mutations disabled. Never run two delivery
executors against the same account on one device. An app-level feature flag
alone is not a cross-process lock; retain file locking and revision checks.

During rollout, write only formats both versions have proved they can read
and update without losing fields. Refuse an unsupported schema or missing key
without overwriting anything. Pause rollout on data loss, isolation failure,
unexpected traffic or duplicate delivery. Revert to the previous client only
after a tested reverse transition over the **latest** durable state. Otherwise
disable affected writes and ship a forward repair; never restore a stale queue
or repeat provider effects from a backup.

## Delivery order and acceptance

Keep a parity ledger per workflow: baseline revision, supported providers and
platforms, observable outcomes, matching synthetic and native tests, live evidence
and remaining gaps. Add safety fixes to both paths while they coexist. Record
other new work explicitly rather than chasing an unbounded moving baseline.

| Stage                                 | Deliverable                                                                                                                                                                        | Exit check                                                                                                                                                                                                                                                                                    |
| ------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Pilot, three weeks with two engineers | Week 1: baseline, both app targets, package facade and signed fixture. Week 2: cached Inbox, safe reader and one Gmail action. Week 3: relaunch, failure injection and comparison. | On phone, tablet and Mac, open cached mail offline, queue Archive, reconnect to a controlled provider and prove one effective change after restart. Inject a lost Send reply in a synthetic delivery test and prove no second submission. Measure the same release workloads in both clients. |
| Gmail beta                            | Sign-in, trust, incremental sync, search, compose, attachments, Undo and delivery                                                                                                  | A later device cannot read mail from sign-in alone. Exercise recovery and revocation. Interrupt autosave, claim and handoff separately. Verify recipients, attachments and Sent results using protected Gmail accounts.                                                                       |
| Provider parity                       | Graph, IMAP/SMTP, multiple connections, Profiles and unified views                                                                                                                 | Expire a Graph delta link, reset IMAP UIDVALIDITY, recreate a Gmail label and fail Sent filing after SMTP success. Verify no cross-account presentation, lost intent or resubmission. Repeat the required real-provider scenarios.                                                            |
| Workflow parity                       | Settings, keyboard and bulk actions, notifications, assistance, localization and system integrations                                                                               | Replay the maintained journeys, including iPad resizing during editing, two independent Mac windows, background wake and notification actions after account changes. Resolve every ledger gap or obtain explicit scope approval.                                                              |
| Cutover                               | Signed upgrade, reverse transition, staged TestFlight rollout and release archives                                                                                                 | Preserve Drafts, files, offline mail, trust and pending sends across both transitions. Verify privacy manifests, URL callbacks, push environments, notices, symbols and release-only dependencies. Retire the prior hosts only after rollout and rollback evidence is accepted.               |

Use [Swift Testing](https://developer.apple.com/documentation/testing) for package
integration tests and adapt the existing [mobile](../../apps/mobile/native-tests/InboxTests.swift)
and [Mac](../../apps/macos/native-tests/WindowTests.swift) XCTest UI journeys.
Feed both engines identical synthetic traces with fixed clocks and identifiers.
Compare normalized visible state, durable records, provider requests and effect
counts after each interruption, not ciphertext bytes or view structure. Preserve
the [mock versus real evidence distinction](../adr/testing.md#adr-0060-pair-mocked-mail-journeys-with-real-integration-evidence).
Run the signed store tests and the required controlled standards server,
protected Gmail, iCloud Mail and Seznam Email scenarios under the
[current qualification scope](../adr/0069-expand-the-apple-launch-to-power-user-mail.md).
The [8 December 2026 waiver](../adr/0069-expand-the-apple-launch-to-power-user-mail.md#personal-outlookcom-release-waiver-2026-12-08)
removes the remaining live personal Outlook.com checks, not deterministic,
mocked-provider or native checks. Keep unrun scenarios recorded as limitations,
not passes. Any new live Outlook.com cutover requirement needs separate approval.

Include two failure cases in the parity ledger: revoke the device after claim
and verify zero provider submissions; type immediately before Close, Save or
Send and verify the final edit survives or the operation stops. Terminate the
editor before acknowledgement to prove a stale Draft cannot be sent.

**Pilot decision.** Measure cached mailbox navigation from selection to
interactive content. Compare p95 on matched signed Release builds for each
reference device. Require a repeatable improvement over the maintained client
beyond observed run-to-run variation. Record raw samples, device and build
details, peak memory, main-thread stalls and implementation effort. Measure
provider latency separately.
Use the [reference devices and workloads](../agents/native-validation.md#performance-qualification):
warm-cache launch at most 1 second p95, cached switches and opens at most 200 ms
p95, empty composer at most 300 ms p95, next-frame editing feedback and no
100 ms stalls. Test only implemented interactions at each stage; missing hardware
or workflows remain deferred, never passing. Bring the evidence to
[#4318](https://github.com/unwired-dev/product/issues/4318) for owner approval
before proceeding. Stop or narrow the rewrite if the benefit is immaterial,
evidence is missing or the data and delivery checks fail.

## Planning estimate

Allow **24–38 engineer-months** for current-client parity: 2–3 for foundations,
3–5 for identity and Private Sync, 5–8 for providers and offline mail, 6–9 for
interfaces and reading, 4–6 for composition and delivery, and 4–7 for migration
and qualification. The pilot is included. With three experienced engineers,
plan for roughly **10–16 calendar months**, allowing for dependencies and review.
These are estimates, not measured throughput. Re-estimate after the pilot using
observed porting and test effort, parser results and outstanding provider risks.
Exclude new launch features, a custom advanced rich-text editor, a new database,
other operating systems and a backend rewrite.
