# Messages and delivery: architecture notes

Architecture notes for [docs/product/messages-and-delivery.md](../../product/messages-and-delivery.md).
Extracted passages retain their source scope; prototype details do not establish
replacement requirements or release qualification.

## Scope

The replacement keeps queued delivery on its originating device under
[ADR 0062](../../adr/outbox.md#adr-0062-keep-queued-delivery-on-its-originating-device),
except Scheduled Send, which the provider or any Trusted Device of the Profile
delivers under [ADR 0076](../../adr/outbox.md#adr-0076-deliver-scheduled-sends-from-any-trusted-device-or-the-provider).

## Decisions and scope

- [Provider-hosted Draft authority and cross-client editing](../../adr/drafts.md#adr-0074-use-provider-hosted-drafts-for-cross-client-editing)
- [Power-user Apple launch scope](../../adr/0069-expand-the-apple-launch-to-power-user-mail.md)
- [Original replacement scope](../../adr/platform.md#adr-0059-replace-the-client-for-a-shared-cross-platform-product)
- [Keep queued delivery on its originating device](../../adr/outbox.md#adr-0062-keep-queued-delivery-on-its-originating-device)
- [Deliver Scheduled Sends from any trusted device or the provider](../../adr/outbox.md#adr-0076-deliver-scheduled-sends-from-any-trusted-device-or-the-provider)
- [Model Outbox delivery as immutable attempts](../../adr/outbox.md#adr-0016-model-outbox-delivery-as-immutable-attempts)
- [Use semantic rich-text Drafts with encrypted assets](../../adr/drafts.md#adr-0025-use-semantic-rich-text-drafts-with-encrypted-assets)
- [Scope verified Sending Identities to Mail Profiles](../../adr/outbox.md#adr-0054-scope-verified-sending-identities-to-mail-profiles)

[The documentation index](../../README.md) explains ADR precedence and separates
current replacement work from prototype maintenance and historical plans.

## Stable Provider Message Identity

Gmail uses its immutable message resource ID; Microsoft Graph connections require immutable IDs; IMAP uses its immutable provider-mailbox identity plus UIDVALIDITY and UID; POP3 connections require UIDL; and Exchange uses its provider item identity.

Provider adapters retain a verified repair mapping for provider-issued identity changes such as moves; if repair is ambiguous or unavailable, they create a distinct product record rather than applying product state to the wrong message.

## Stable Thread Identity

Stable Thread Identity is derived from a reliable provider conversation identity or verified RFC reply linkage.

## Prototype composer presentation

- Composer expansion is transient to the open editor and never changes how a later Draft opens; the legacy synchronized partial-or-full opening preference is ignored after migration and removed only after older clients are fenced out

## Provider submission and Draft lifetime

The Private Sync Draft mechanisms below retain their historical and current
implementation scope. [ADR 0074](../../adr/drafts.md#adr-0074-use-provider-hosted-drafts-for-cross-client-editing)
supersedes them for the maintained launch target, with requirements owned by the
[launch contract](../../product/power-user-launch.md#confirmed-scope-additions-from-2026-10-24).
That replacement remains unimplemented; Outbox admission and uncertain-outcome
safety remain required.

- Before attempting that Sent append, the trusted device encrypts the exact accepted MIME in a connection-scoped journal; a stable RFC Message-ID prevents duplicate appends during recovery, and the journal is removed only after Sent containment or append is confirmed

- The Apple Share Extension binds explicit shared content to the device-local **Startup Profile** and its Default Sending Identity, authenticates before revealing a locked Profile, stores only an encrypted **Share Intake Draft** in the shared App Group, and opens the normal composer without a direct-send path or backend-readable copy

- Sending removes a **Draft** only after the outgoing message is durably admitted to the **Outbox**, which atomically retains the complete rendered MIME payload and referenced Draft Assets until the attempt becomes terminal or is cancelled

- **Draft Assets** synchronize through **Private Sync** as independently encrypted, verified chunks; Send remains unavailable until every required asset is complete and valid on the sending device

- Discarding a **Draft** or durably admitting it to the **Outbox** writes a synchronized tombstone. If an offline edit conflicts with that tombstone, the tombstone preserves the sent or discarded Draft while the edit is materialized as a user-visible conflicted Draft copy; referenced Draft Assets remain retained until the conflict copy is resolved or discarded, then become eligible for cleanup

## Historical cross-device scheduling

Immediate queued delivery remains on its originating device under
[ADR 0062](../../adr/outbox.md#adr-0062-keep-queued-delivery-on-its-originating-device);
[ADR 0076](../../adr/outbox.md#adr-0076-deliver-scheduled-sends-from-any-trusted-device-or-the-provider) governs Scheduled Send.
The [operational delivery contract](../../product/messages-and-delivery.md#historical-cross-device-scheduling)
owns agreed future Send Reminder requirements; archiving the old protocol does
not remove them or authorize cross-device takeover of immediate queued delivery.

## Reader loading

The conversation reader's load coordinator gives bodies intersecting the visible
viewport priority over every off-screen body and immediately reprioritizes when
scrolling changes visibility.

The [2026-10-06 ADR 0029 amendment](../../adr/0029-sanitize-html-before-webkit-rendering.md#amendment--2026-10-06)
accepts all visible, sanitized CID references on explicit open within per-message
and shared presentation bounds, without viewport admission. Remote Message
Content retains its viewport or one-viewport-margin rule under
[#763](https://github.com/unwired-dev/product/issues/763). This distinction also
amends the combined image clauses in ADR 0012 and ADR 0018; it does not change
body priority or scroll anchoring.
