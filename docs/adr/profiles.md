# Profile ownership, lifecycle and Settings

- [ADR 0048: Separate encrypted Mail Profile ownership from legacy records](#adr-0048-separate-encrypted-mail-profile-ownership-from-legacy-records)
- [ADR 0050: Commit Mail Profile lifecycle changes atomically](#adr-0050-commit-mail-profile-lifecycle-changes-atomically)
- [ADR 0050: Scope each window to one Mail Profile](#adr-0050-scope-each-window-to-one-mail-profile)
- [ADR 0050: Separate synchronized Quiet from device-local Profile Lock](#adr-0050-separate-synchronized-quiet-from-device-local-profile-lock)
- [ADR 0055: Integrate Profile-scoped Settings behind the release gate](#adr-0055-integrate-profile-scoped-settings-behind-the-release-gate)
- [ADR 0058: Present Settings as independent navigation](#adr-0058-present-settings-as-independent-navigation)

## ADR 0048: Separate encrypted Mail Profile ownership from legacy records

### Replacement staging amendment — 2026-10-11

The foundation in [#644](https://github.com/unwired-dev/product/issues/644)
adds explicit ownership only to the decoded TypeScript `MailboxConnection`.
An absent `profile` decodes as `defaultProfile = 'default'`, unique within one
Product Account. It leaves native registration storage, synchronized mailbox
descriptors, credentials, encrypted records and all existing identifiers intact.
The Default Profile uses the existing Product Account record scope.

With only one Profile, changing descriptor epochs and removal reconciliation
would add migration risk without changing ownership. For this stage only, the
account-local sentinel supersedes the prototype's deterministic digest and
first-load assignment write. Multiple Profiles require synchronized assignments
and incompatible-client fencing first. The prototype's record layout below is
not a selection of the maintained clients' multi-Profile protocol.

### Replacement connection-bound routing amendment — 2026-10-17

Issue [#921](https://github.com/unwired-dev/product/issues/921) applies the
synchronized connection ownership introduced by #920 to Draft presentation and
Mail Assistance. For connection-bound Drafts, assets, delivery claims, schedules
and push routes, retain the existing opaque transport address across a connection
transfer. Resolve their logical owner through the connection's current encrypted
assignment. This qualifies the new-Profile namespace rule below for these
connection-bound records; Profile-wide configuration keeps its separate scope.

Keep addresses immutable. Readdressing a claim could authorize a second delivery, while
connection ownership can change without moving ciphertext or exposing readable
Profile state to Convex. Synchronization, delivery and content-free push wakes
remain account-wide, including inactive and temporarily quarantined connections.
Presentation hides quarantined connections' Drafts and Outbox entries.

Use one device-local Mail Assistance switch per
Profile in Account Settings, rather than tying the Profile-less Mac Settings
window to a mail window. A Draft uses its sender connection's current Profile
consent. Moving that connection retires captured assistance even when both
Profiles have consent. App creation, switching, restored-window and incompatible
client fences remain #922 work; this amendment is not native or live-provider
qualification. Additional Settings rows require the design workflow before app
enablement exposes them.

### Context

Mail Profiles must partition Mailbox Connections and product-owned state inside one Product Account. Existing Product Sync records were deployed before Profiles and use Product Account-scoped identifiers. Moving or copying those records during the foundation migration would create duplication, partial-migration, rollback, and mixed-version risks. Embedding Profile ownership in the existing Mailbox Connection payload would also let an older client erase ownership fields when it rewrites the legacy schema.

Provider credentials are device-local Mailbox Authorizations and must remain outside Product Sync.

### Decision

Store Profile definitions, explicit Mailbox Connection assignments, and Profile-field conflict copies in a dedicated `mail-profiles-primary` typed Product Sync singleton. The payload is encrypted through the existing record boundary; the backend sees only opaque ciphertext and the stable payload identifier.

Derive one opaque Default Profile identity deterministically from the Product Account identity. On first Profile-aware load, create that Profile and assign every active unassigned Mailbox Connection to it. Reconciliation is idempotent: it retains assignments while a connection is absent from the current payload, removes them only after an explicit connection-removal tombstone, rejects duplicate or dangling assignments, and assigns connections created by an older client to the Default Profile on the next load.

The Default Profile keeps a legacy Product Account record scope. Existing Categories, Mail Views, workflow preferences, notification rules, sending identities, product-owned organization, automation, and return-to-attention records therefore remain at their deployed encrypted identifiers and become Default Profile-owned without being copied or reset. New Profiles use an opaque Profile namespace for future Profile-owned records.

Profile-aware connection queries require a `MailProfileId` and fail closed for an unknown Profile. Profile edits compare each changed field with the caller's base value: non-overlapping changes merge, while a same-field divergence preserves the competing value as an explicit conflict copy. Wall clocks and upload order do not select a winner.

### Consequences

- A legacy client can continue updating Mailbox Connections without deleting Profile definitions or assignments because ownership is a separate encrypted record.
- The migration is rollback-safe: disabling the Profile feature leaves all legacy product-owned records and provider credentials in their original locations.
- A connection added by a legacy client is temporarily visible only through legacy paths; the next Profile reconciliation assigns it to the Default Profile before Profile-scoped presentation.
- A temporarily absent connection retains its prior Profile ownership when it returns. An explicit removal tombstone deletes that ownership, so a later recreation is assigned to the Default Profile.
- Retained ownership remains inside the encrypted Profile record; provider credentials remain device-local and outside the Profile privacy boundary.
- Profile lifecycle, atomic connection transfer, window selection, device-local Profile Lock, and complete Settings integration remain separate child work built on this ownership record.
- Product Sync exports can include the encrypted Profile record and ownership relationships without provider credentials or plaintext mail.

## ADR 0050: Commit Mail Profile lifecycle changes atomically

### Context

Creating, duplicating, transferring, and deleting Mail Profiles can change the encrypted Profile ownership record together with several Profile-scoped Product Sync records. Committing those writes independently could expose partial ownership, duplicate a connection, or leave reviewed configuration in the wrong Profile after a conflict or cancellation. The backend cannot inspect this state because the payloads are end-to-end encrypted.

Profile duplication must also avoid copying connection-bound or operational state. A transfer must retain the Mailbox Connection's stable identity and device-local authorization while system Categories keep their destination semantics and only reviewed custom Categories are copied.

### Decision

Add an authenticated opaque Product Sync compare-and-swap mutation that validates every read, write, and delete revision before applying a batch in one Convex transaction. The backend enforces authentication, Product Sync key epoch, identifier uniqueness, and a bounded batch size, but does not interpret encrypted Profile content.

Implement Profile lifecycle operations at the Mail Profile service boundary:

- Creating a Profile first records an empty Profile draft in device-local protected storage. Its opaque identity, default quiet state, name, and appearance remain editable while offline; retry later publishes that same identity through encrypted Product Sync.
- Duplicating a Profile accepts an explicit review containing the source revision and configuration kinds. It copies only allowlisted Profile-scoped Categories, Mail Views, and templates. It does not copy connections, authorizations, mail, Drafts, Outbox attempts, history, or connection-scoped pins.
- Transferring a connection keeps its identifier and authorization generation, atomically changes its Profile assignment, and copies only explicitly reviewed custom Category definitions. Destination system Categories are selected by their existing semantic identifiers; source Profile-wide preferences remain unchanged.
- Deleting a Profile requires a current review proving that it is not the final Profile, owns no connections, and has no unresolved Drafts, Outbox attempts, or pending actions. Its scoped encrypted records and Profile definition are then removed together.

Every lifecycle review carries the authoritative Profile-record revision. Conflicts return current opaque records so the client can refresh and retry; cancellation or any failed precondition commits nothing. Deterministic duplication identifiers make retries idempotent.

### Consequences

- The encrypted ownership record and its dependent encrypted configuration cannot diverge during lifecycle changes.
- The backend gains a general bounded atomic primitive without learning Profile names, ownership, or configuration.
- Profile lifecycle remains a reviewed domain operation; Settings presentation and user flows remain separate work.
- Offline Profile drafts survive relaunch and retain pending edits until an authoritative encrypted write succeeds.
- Large reviewed copies must be narrowed if they exceed the transaction limit.

## ADR 0050: Scope each window to one Mail Profile

### External compose amendment, 2026-11-09

The agreed [external compose requirements](../product/apple-system-and-legal-readiness.md#default-mail-setup-and-incoming-links)
use the device-local Startup Profile for untargeted incoming `mailto:` requests,
consistent with Share intake. This chooses the initial sending context while
preserving existing Drafts; ordinary window restoration keeps the precedence
below. The approved requirements do not establish implemented or qualified
native support.

### Context

Mail Profile ownership is synchronized and encrypted, but the Profile a person is currently viewing is presentation state. Synchronizing an active Profile would make one device or window unexpectedly redirect another. Treating the Startup Profile as the synchronized Default Profile would also collapse two distinct decisions: lossless ownership migration and where a new local window begins.

Provider synchronization, queued delivery, and notifications must continue for inactive Profiles. Presentation, search, and actions must never aggregate connections from different Profiles.

### Decision

Resolve one active Profile per app scene in this order: an explicit targeted route, the scene's restored device-local Profile, the device-local Startup Profile, then the synchronized Default Profile. Ignore identifiers that are absent from the current encrypted Profile snapshot. iPadOS and Mac Catalyst support multiple scenes so two windows may hold different active Profiles concurrently.

Filter every mail-shell connection input through the active Profile's encrypted connection assignments. Keep automatic provider synchronization and Outbox resumption account-wide so inactive Profiles remain current. A manual Refresh All action is scoped to the active Profile because it is a visible workspace action.

Use a curated Profile appearance vocabulary. The switcher and message toolbar show the Profile name, SF Symbol, color, and a textual symbol/color description so color is never the only identity cue. Profile-aware local notifications use the same name and textual appearance, carry only the opaque Profile identifier, and route through `unwired-mail://mail?profileId=<opaque-id>`.

Keep the active Profile in scene-local storage and the Startup Profile in Product-Account-scoped device-local preferences. Deep-link routing retains a pending opaque Profile target across account bootstrap, then consumes it once the encrypted Profile snapshot is available.

Before changing Profile, synchronously park the latest observed composer value under its source Profile. The active Profile changes only after parking succeeds; a parking failure leaves the window in the source Profile and exposes the error. Returning to that Profile resumes the parked composer.

### Consequences

- Restoring or opening one window cannot redirect another window or another device.
- Normal mail navigation fails closed while Profile ownership is unavailable instead of briefly combining Profiles.
- Inactive Profiles continue background synchronization without appearing in the active window.
- Search, Spotlight, and notification producers can use one opaque Profile deep-link contract without including Profile names or mail content.
- Profile lifecycle, connection transfer, Quiet, Lock, and complete Settings integration remain owned by their separate child issues.

## ADR 0050: Separate synchronized Quiet from device-local Profile Lock

### Context

Mail Profiles need two interruption controls with different trust and synchronization boundaries. Quiet is user workflow intent that should converge across Trusted Devices. Profile Lock protects what one physical device can reveal and must not create a synchronized authentication secret or weaken background mail reliability.

### Decision

Store each Profile's Quiet state in the existing end-to-end encrypted Mail Profile definition. Quiet is either inactive, indefinite, or active until one absolute timestamp. Trusted Devices merge it through the existing per-field Profile conflict contract. Active Quiet suppresses visible notifications and proactive suggestions, while an unavailable authoritative Profile state fails closed for notification presentation.

Store Profile Lock enablement and its background grace period only in device-local preferences, scoped by Product Account and Profile. Enabling, disabling, and unlocking use the operating system's device-owner authentication policy, which permits Face ID, Touch ID, or the device passcode. The default background grace period is five minutes; explicit lock and protected-data loss lock immediately.

Lock is a presentation boundary, not a synchronization boundary. The mail shell remains alive but hidden from rendering, hit testing, and accessibility while a lock overlay is shown, so mailbox synchronization, local indexing, Outbox, and Scheduled Send work continue. Lock removes the Profile's Core Spotlight domain. Deep links still enter the concealed shell and cannot reveal content before authentication. A Profile with device-local lock enabled suppresses content-bearing notification presentation on that device.

Core Spotlight mail indexing is separately off by default and stored as a device-local preference scoped by Product Account and Profile. The complete-file-protection index contains only sender, recipients, subject, date, Profile, Mailbox Connection, and a stable exact-message deep link. It never contains bodies or attachments and has no Product Sync or backend path. Reconciliation uses already-local metadata, removes stale entries after message deletion, authorization revocation, connection transfer, or Profile deletion, and performs no body fetch. A locked Profile cannot reindex until authenticated content reveal resumes.

### Consequences

- Quiet and Resume converge without exposing their plaintext to the backend.
- A device can choose stronger local protection without changing another Trusted Device.
- Unknown Profile ownership or unreadable synchronized Quiet state cannot accidentally produce a visible notification.
- Locking does not suspend background mail work, but Spotlight results for that Profile must be rebuilt by the indexing path after a later authenticated unlock.
- The integration layer that adds multi-Profile selection must call the interruption model with the selected Profile identity; the Default Profile remains the safe fallback until then.

### Amendment — 2026-12-18: Unresolved Quiet conflicts

The product owner decided what applies while two Trusted Devices' changes to the
same Quiet or Quiet Schedule value wait for an explicit choice
([ADR 0022](product-sync.md#adr-0022-save-workflow-preferences-offline-with-explicit-conflicts)):
the quieter result. Compare whole versions, not single fields: a version is the
Profile's Quiet state and Quiet Schedule with one device's values in every
conflicting field. A notification is held back when either version would hold it
back. So Quiet wins over Notify, an end at 7:30 wins over 7:00, 21:00–07:00 and
22:00–08:00 together hold back 21:00–08:00, and 09:00–10:00 and 17:00–18:00 hold
back both periods and nothing between them. An unresolved conflict therefore never
shows a notification that one device was told to hold back. The choice then applies
on every Trusted Device.

## ADR 0055: Integrate Profile-scoped Settings behind the release gate

Status: released by issue #133 after the gate's dependencies closed. The adaptive Settings
experience is now the only Settings presentation; the legacy Account Settings sheet was removed.

### Context

Mail Profile ownership, lifecycle transactions, per-window selection, Categories, notifications,
and Sending Identities landed as separate slices. The remaining integration must prevent a
Profile-owned setting from leaking into another Profile, preserve pre-Profile data for older app
versions, and expose lifecycle controls without prematurely replacing production Account Settings.

Some Settings are intentionally device-local. Moving those values into Product Sync merely for a
uniform Settings implementation would weaken the privacy boundary and cause one window or device
to redirect another.

### Decision

Resolve every Profile-owned Settings store from the active Profile's `MailProfileRecordScope`.
Compose preferences, Signatures, Inbox preferences, Categories, Templates, Sending Identities,
and proactive-suggestion preferences receive independent local and encrypted Product Sync
namespaces. Shared session caches retain one store per scope so two windows using different
Profiles cannot retire or replace each other's state.

Keep the migrated Default Profile on the deployed Product Account-scoped identifiers. New Profiles
use opaque `mail-profile-v1.<profile-id>` identifiers. An older client therefore continues to read
and write the Default Profile in place and ignores records belonging to Profiles it does not
understand; migration does not copy, reset, or fork existing preferences.

Add a Mail Profiles destination to the adaptive Settings registry. It uses the existing atomic
lifecycle service for creation, reviewed duplication, connection transfer, and deletion. Deletion
preflight counts Profile Drafts plus connection-owned Outbox attempts and pending Provider Mail
Actions before submitting the current lifecycle review. Startup Profile selection remains
Product-Account-scoped device state.

Retain the current production Account Settings entry point. The adaptive Settings entry point and
Mail Profiles destination remain development-only until the complete Settings release gate has
passed on iPhone, iPad, and macOS, including mixed-version and simultaneous-window validation.

Product Sync export continues to include encrypted Profile ownership and Profile-scoped records.
Provider credentials, device-local Settings, window restoration, Profile Lock, and Startup Profile
remain outside the export.

### Consequences

- Editing one Profile cannot mutate another Profile's local or synchronized preferences.
- Existing users and older clients keep one lossless Default Profile view of deployed settings.
- Multiple windows can retain independent Profile stores without cache retirement races.
- Lifecycle operations are reviewable and atomic, while offline names and styles remain retryable.
- The complete experience is implemented for release validation without changing the production
  Settings entry point.

## ADR 0058: Present Settings as independent navigation

Settings is navigation-owned state independent from mailbox synchronization and composer presentation. Mac and Catalyst open a dedicated native Settings window through either the Settings command or `Command-,`, leaving each mail window usable. iPad navigates to an in-app two-column Settings workspace, while iPhone pushes its one-column Settings list into the existing navigation stack. None of these presentations uses the composer's sheet, full-screen, expansion, or Draft state.

Opening Settings or a deep-linked Settings destination resolves from locally available account and Profile configuration and never waits for Thread, message-body, inline-image, remote-image, prefetch, or historical synchronization work. This decision replaces only the presentation aspect of ADR-0055; its Profile-scoping and storage boundaries remain in force.

The Settings shell always opens from local state. When one destination cannot load or save, that detail pane retains its existing values and presents a concise inline error with Retry; the sidebar and every unrelated destination remain usable. A destination failure never replaces or dismisses the whole Settings workspace.
