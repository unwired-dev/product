---
status: accepted
---

# Expand the Apple launch to power-user mail

## Export cached mail on the device, 2026-12-17

The [owner's decision on #4290](https://github.com/unwired-dev/product/issues/4290#issuecomment-7812177578)
supersedes the bulk export deferral below only for mail already cached on the
device. At launch, a person can save a readable snapshot by mailbox as EML or
MBOX files with a JSON manifest. Bulk import and export of uncached mail remain
deferred.

The snapshot lets people read their mail outside the app without contacting
a server. It can be incomplete, and anyone with access to the files can read
them. Before writing, explain that the export is unencrypted and require
confirmation. Save only on the device. Exclude keys, passwords and other
secrets. Make no server requests.

The [owner's decision of 2026-12-18](https://github.com/unwired-dev/product/issues/4290#issuecomment-7833208034)
fixes the iPhone and iPad destination: each export goes to a new folder under Unwired Mail in
On My iPhone or On My iPad, without a save picker, because a picker can write
to iCloud Drive and other file providers.

## Personal Outlook.com release waiver, 2026-12-08

The owner accepted the existing personal Outlook.com evidence for public release in
[#855](https://github.com/unwired-dev/product/issues/855) and waived the remaining
checks that need a real Outlook.com account, including the Mac mail loop,
authorization recovery and uncertain delivery. The unrun scenarios stay qualification
limitations, listed in the [certification status](../microsoft-mail.md#certification-status);
deterministic, mocked-provider and native checks continue. For personal Outlook.com
this supersedes the 2026-11-30 live-evidence requirement below and the decision's
requirement of real evidence on all three maintained Apple hosts, including the Mac
mail loop.

## Personal Outlook.com certification acceptance, 2026-11-30

The owner accepted the recorded personal Outlook.com evidence as completing
[#637](https://github.com/unwired-dev/product/issues/637). The
[certification status](../microsoft-mail.md#certification-status) lists the covered
scenarios and the remaining checks. Public release then required live evidence for
those checks in [#855](https://github.com/unwired-dev/product/issues/855), including
the Mac mail loop, authorization recovery and uncertain delivery.

## IMAP and SMTP certification acceptance, 2026-11-30

The owner accepted the recorded evidence as completing the iCloud Mail, Seznam Email
and controlled standards server certification of
[#632](https://github.com/unwired-dev/product/issues/632). The
[certification status](../imap-mailboxes.md#certification-status) lists the certified
combinations and the outcome of the scenarios not exercised. An accepted scenario is
recorded as not exercised, never as passed, and a gap it does not list as accepted is
not waived.

The scenarios it assigns to [#855](https://github.com/unwired-dev/product/issues/855)
still gate public release: **Delivery unknown** recovery, an interrupted move, a refused
and repaired password, a chosen Spam folder, inline images, the star, Undo Send and
background refresh on devices. The scenarios it lists as accepted are not release gates
of their own, which narrows the 2026-11-17 amendment below and the three-host evidence
requirement for those scenarios only. The other launch requirements, device-local
credential boundary and delivery safety decisions are unchanged.

## IMAP and SMTP certification amendment, 2026-11-17

The owner selected Seznam Email's free hosted mailboxes instead of Fastmail for
the maintained clients' launch certification. Certify dedicated iCloud Mail and
Seznam Email mailboxes plus the controlled standards server under
[#632](https://github.com/unwired-dev/product/issues/632); provisioning remains in
[#1103](https://github.com/unwired-dev/product/issues/1103). The
[provider research](../research/free-imap-smtp-provider.md) records the documented
transports and signup requirements. Seznam uses the existing Other IMAP Account
setup and reviewed server catalog. Fastmail's existing setup remains available,
but Fastmail is no longer a required launch certification target.

This changes the required provider pair, not the qualification scenarios,
device-local credential boundary or need for real evidence on the maintained
Apple hosts. Prototype Fastmail certification does not certify Seznam or the
maintained clients.

## Usability amendment — 2026-11-11

[ADR 0077](0077-remove-friction-that-privacy-does-not-require.md) replaces the explicit online search below with automatic provider search when
online, and the generic-by-default and optional-preview notification controls
with previews by default. The
[launch specification](../product/power-user-launch.md#confirmed-usability-decisions-from-2026-11-11)
lists the launch requirements it adds and the follow-ups after launch.

## Private Cloud Mail Assistance amendment — 2026-10-28

[ADR 0075](assistance.md#adr-0075-prefer-private-cloud-compute-for-separately-authorized-mail-assistance)
qualifies the retained on-device-only assistance requirement with a separately
opted-in PCC mode. It adds no core-mail or on-device release gate and leaves the
other launch requirements unchanged. Background PCC remains deferred, except for the
three later features in its [2026-12-22 amendment](assistance.md#background-features-amendment--2026-12-22).

## Continued interview amendment, 2026-10-24

The owner confirmed the [additional launch requirements](../product/power-user-launch.md#confirmed-scope-additions-from-2026-10-24),
including larger Microsoft sends, invitation responses with separate optional
calendar addition, automatic valid organizer updates for opted-in events and
lossless provider-hosted Draft editing. [ADR 0074](drafts.md#adr-0074-use-provider-hosted-drafts-for-cross-client-editing)
records the changed Draft authority and privacy tradeoff.
[ADR 0045](attachments.md#adr-0045-invitation-launch-amendment-2026-10-24)
records the narrow supersession of repeated Calendar review. Other privacy,
delivery and platform requirements remain in force. Runtime work remains pending;
the specification owns qualification coverage.

## Context

The product owner completed the feature-gap interview on 2026-10-11 and
explicitly confirmed the requirements in
[Power-user mail launch](../product/power-user-launch.md). The earlier focused
Gmail release is now an intermediate beta, not the public launch target.
[Documentation #843](https://github.com/unwired-dev/product/issues/843) records
the reconciliation; [launch #844](https://github.com/unwired-dev/product/issues/844)
tracks implementation and qualification. This decision records that confirmed
scope without claiming that the capabilities are implemented.

## Decision

Launch on the maintained iPhone, iPad and Mac hosts with Gmail, IMAP/SMTP and
Microsoft mail. Certify iCloud Mail and Seznam Email, allow reviewed manual setup for
compatible standards-based servers, and make no universal compatibility promise.
Microsoft mail covers personal Outlook.com and work/school users' own mailboxes;
shared and delegated mailboxes follow later. POP3 and on-premises Exchange/EWS
remain outside this launch. Google and Apple remain the launch Product Sign-In
Providers. Microsoft mailbox authorization is separate from Microsoft Product
Sign-In and linking, which remain follow-up work.

Serve an individual using multiple Mailbox Connections. Include optional Work
and Personal Mail Profiles, beginning with one Default Profile without forced
setup. Each Profile separates mailbox collections, unified Inbox, search,
sending defaults and notification policy. Profile adoption must preserve existing
connections, Drafts and queued work; it cannot reuse the one-time unused
development-data reset.

Prioritize dependable everyday mail before Catch Up and new AI experiences.
The launch specification owns the complete observable requirements: mailbox
navigation and conversations, reliable delivery and Draft exits, power-user
keyboard and bulk workflows, search, sending identities, templates, Snooze,
reply-aware Follow-Up Nudges, deterministic Mail Rules, notification controls and
native mail workflows. Scheduled Send does not become a launch gate merely
because Snooze and Follow-Up Nudges are included.

Progressively backfill complete provider-visible historical metadata without
blocking initial use. Offline search covers synchronized metadata and downloaded
body content, exposes incomplete coverage, and offers explicit online search for
the remainder. Replace the fixed ordinary-body-cache launch quota with
user-configurable storage controls; this decision chooses no replacement quota.
Keep Offline is an explicit device-local retention request for conversations or
folders, optionally including attachments. Completed retained content survives
ordinary cache eviction until released, subject to the existing deletion and
authorization boundaries. Pin remains a separate workflow preference.

Keep all retained mail encrypted locally and preserve account, Profile,
connection and message isolation. Keep Offline does not authorize remote-image
requests or bypass attachment admission and size limits. Its explicit retention
supersedes ordinary body and attachment eviction only for selected retained
content; the implementation slices must define and qualify storage admission,
failure reporting and cleanup.

Mail Rules execute on trusted devices and catch up when those clients resume,
with visible pending work. Their conditions, historical previews and organization
actions do not imply AI inference, backend-readable mail or always-on provider
execution. Quiet hours and sender/rule notification filtering extend the existing
permission, per-connection, generic-by-default and optional-preview controls.
Notifications still exclude historical synchronization and do not depend on AI
categorization.

The receive, find, read, organize, compose, reply, send and recovery journeys need
real evidence across all launch providers and all three maintained Apple hosts.
Mock journeys and prototype features are not provider or native qualification.
Public store release waits for
[expanded qualification #855](https://github.com/unwired-dev/product/issues/855).
The intermediate Gmail TestFlight milestone does not gate starting the promoted
provider and Profile work.

## Supersession and retained boundaries

This decision supersedes only the affected launch-scope clauses:

- [ADR 0059](platform.md#adr-0059-replace-the-client-for-a-shared-cross-platform-product):
  Gmail-only launch, deferral of optional Profiles and deterministic Mail Rules,
  fixed 500 MB ordinary body-cache launch policy, and provider-only body search.
- [ADR 0060](testing.md#adr-0060-pair-mocked-mail-journeys-with-real-integration-evidence):
  Gmail-only first-release integration scope. Real IMAP/SMTP and Microsoft
  evidence is now required too.
- [ADR 0061](accounts.md#adr-0061-separate-product-identity-from-registration-mailbox-authorization):
  Gmail-only mailbox setup scope. Product identity, device trust and each
  provider's verified mailbox consent remain separate.
- [ADR 0006](local-mail.md#adr-0006-local-metadata-search-and-provider-full-text-search):
  provider-only full-text search for launch. Downloaded bodies are searchable
  offline without adding a backend-readable index.
- [ADR 0012](local-mail.md#adr-0012-use-local-first-metadata-and-a-bounded-encrypted-body-cache) and
  [ADR 0030](attachments.md#adr-0030-gate-incoming-attachment-downloads-in-message-presentation): fixed ordinary-cache
  launch quota and eviction of explicitly retained offline content. Existing
  encryption, resource admission, remote-content consent and cleanup remain.

The privacy, enrollment, recovery, deletion and transport decisions remain in
force. The originating-device Outbox, default 10-second Undo Send, required
content-free atomic Convex send admission and uncertain-outcome protections in
[ADR 0062](outbox.md#adr-0062-keep-queued-delivery-on-its-originating-device) apply to every
launch provider. Provider expansion creates no automatic cross-device delivery
takeover, backend-held provider credentials or alternate uncoordinated send path.

The platform floors remain iOS, iPadOS and macOS 27. Host/workspace and Effect
boundaries remain unchanged. Android, Windows, team/CRM workflows, Spotlight,
bulk mailbox import/export, an independent Mac helper and direct Mac distribution
are later work. Existing assistance privacy and enablement decisions remain;
prioritizing reliable mail does not weaken them. Technical design and measurable
verification belong to the implementation slices rather than this scope record.
