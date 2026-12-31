# Immediate and scheduled delivery

- [ADR 0062: Keep queued delivery on its originating device](#adr-0062-keep-queued-delivery-on-its-originating-device)
- [ADR 0076: Deliver Scheduled Sends from any trusted device or the provider](#adr-0076-deliver-scheduled-sends-from-any-trusted-device-or-the-provider)
- [ADR 0016: Model Outbox delivery as immutable attempts](#adr-0016-model-outbox-delivery-as-immutable-attempts)
- [ADR 0054: Scope verified Sending Identities to Mail Profiles](#adr-0054-scope-verified-sending-identities-to-mail-profiles)
- [ADR 0046: Coordinate private Scheduled Send on trusted devices](#adr-0046-coordinate-private-scheduled-send-on-trusted-devices)

## ADR 0062: Keep queued delivery on its originating device

### Scheduled Send amendment, 2026-11-06

[ADR 0076](#adr-0076-deliver-scheduled-sends-from-any-trusted-device-or-the-provider) supersedes originating-device ownership for Scheduled Send only.
Any Trusted Device of the Profile may manage a Scheduled Send, and the provider
or the first eligible device that claims it delivers it. Immediate Send, the Undo
Send Window and all other queued delivery stay on the originating device as
described below. Content-free atomic send admission and unknown-outcome safety
apply to both.

### Provider Draft amendment, 2026-10-24

[ADR 0074](drafts.md#adr-0074-use-provider-hosted-drafts-for-cross-client-editing) replaces
the Private Sync Draft content and asset transport below with provider-hosted
Drafts for the maintained launch clients. Originating-device delivery ownership,
content-free atomic send admission and unknown-outcome safety remain required.
The [launch contract](../product/power-user-launch.md#confirmed-scope-additions-from-2026-10-24)
owns provider Draft retirement and Undo recovery. These are unimplemented target
changes, not a global lock on external mail clients.

### Notification rules amendment — 2026-12-30

For [#4895](https://github.com/unwired-dev/product/issues/4895), the product owner
extended the credential-only exception below to one read-only query,
`productSync:getNotificationPayload`. A push can arrive after the Google sign-in
expired, and Sign in with Apple cannot renew one after a relaunch. Requiring a
Product Sign-In then loses every new-mail alert.

The query returns one still encrypted record of a kind a device reads before it
alerts: the mailbox (`mailbox.`), its notification switch
(`mailbox-notifications.`), its Mail Profile assignment (`mailbox-profile.`) or a
Profile's Inbox preferences (`profile-inbox-preferences.`). The mailbox record
shows that another device removed or re-added the mailbox. Every other record and
every write keep their sign-in requirement. The device checks are those of the
claim, and a removed device stays refused. The Mail Profile capability check of
the other payload calls still applies.

This adds one exposure: someone who holds a device's credential can read those
encrypted records without a sign-in. They still need the device's keys to open
them. Rules saved on the device were rejected, because a mailbox muted or hidden
elsewhere could then still notify.

### Device-credential claim amendment — 2026-10-22

For [#983](https://github.com/unwired-dev/product/issues/983), the product owner
authorized the content-free delivery claim using the Trusted Device Credential
alone, without Product Sign-In. Sign in with Apple cannot silently renew a
Product Sign-In after relaunch; requiring it for every claim strands otherwise
authorized queued mail. This exception applies only to `draftDelivery:claim` and,
since 2026-12-30, the notification rules above.
Draft synchronization and other account operations retain their own sign-in
requirements. The [Outbox guide](../outbox.md#delivery-rules) owns the observable
contract.

The mutation must verify a live, account-owned Trusted Device with a stored
credential digest and a matching valid credential. Legacy credential-free
fallback, Pending Devices, foreign devices and retained revocation targets grant
no claim authority. Resolve the stored Product Account and check deletion using
its canonical identity. Device verification, deletion checks and claim insertion
remain in one atomic mutation. The caller's account or device identifier alone
is never proof.

Native code retains the account-owner and existing-key checks, credential/key
custody and revoked/deleted-account purge handling. A successful claim does not
replace fresh device verification before provider handoff. Claim identifiers
remain opaque and fixed-length. The first claimant retains ownership, repeating
its claim after a lost reply is idempotent, and claims are deleted with the
Product Account. An unanswered claim grants no submission permission, and
an uncertain provider handoff is never automatically resubmitted. This decision
adds no cross-device takeover or alternate send path and does not qualify real
provider delivery.

### Launch scope amendment — 2026-10-11

The power-user Apple launch extends these delivery protections and required
content-free atomic Convex send admission to every launch provider. Gmail-specific
wording below records the original provider scope; originating-device ownership
and uncertain-outcome protections remain unchanged. See
[ADR 0069](0069-expand-the-apple-launch-to-power-user-mail.md).

The replacement synchronizes rich-text Drafts and their assets through End-to-End
Encrypted Product Sync, preserving conflicting edits instead of silently
overwriting them. When a person presses Send, the originating device owns the
queued delivery. Another device does not automatically take over that Outbox
message. This keeps cross-device drafting while avoiding a distributed delivery
handoff protocol in the first release.

Use a default 10-second Undo Send window before provider handoff. Keep the
uncertain-outcome protection in
[ADR 0016](#adr-0016-model-outbox-delivery-as-immutable-attempts): an ambiguous result must not
cause an automatic resubmission while delivery is unknown. A delay after pressing
Send is not a promise that the provider can recall an already submitted message.

Closing the last Mac window keeps the application running and eligible to process
its queue. Explicit Quit stops synchronization and queued delivery until reopening.
There is no independently running helper in the first release. iPhone and iPad
execution remains best effort under
[ADR 0013](notifications.md#adr-0013-accept-best-effort-background-mail-freshness). Queued delivery therefore
depends on the originating device being able to execute with valid authorization.

Treat Convex as a required service for send admission. Before Gmail submission,
the originating device obtains an atomic, content-free ownership claim for the
synchronized Draft so two devices cannot independently submit it. Offline
composing and queueing remain available; a successful claim is required before
provider handoff. A failed or interrupted claim uses the ordinary pending/error
path and cannot be treated as permission to submit.

Do not build a separate Convex-outage mode, alternate coordinator, or
uncoordinated sending path for the first release. This keeps the required-service
model simple. An expired timer or uncertain claim response never transfers
delivery ownership or overrides the existing uncertain-provider-outcome rule.

## ADR 0076: Deliver Scheduled Sends from any trusted device or the provider

### Context

[ADR 0062](#adr-0062-keep-queued-delivery-on-its-originating-device) keeps queued
delivery on the device where the person pressed Send, and the replacement applied
that rule to Scheduled Send. A scheduled message can wait hours or days, so tying
it to one device that may be closed, offline or lost makes it unreliable. On
6 Nov 2026 the product owner approved the
[#659 Scheduled messages decisions](https://github.com/unwired-dev/product/issues/659#issuecomment-6692821318).
Issues [#1262](https://github.com/unwired-dev/product/issues/1262),
[#1263](https://github.com/unwired-dev/product/issues/1263) and
[#1264](https://github.com/unwired-dev/product/issues/1264) own the acceptance
criteria.

### Decision

A Scheduled Send belongs to the Mail Profile, not to the device that created it.
Any Trusted Device of the Profile can open, edit, reschedule, cancel and Send Now
a Scheduled Send. Every change is revision-fenced, so there is only ever one
current delivery commitment.

**Provider scheduling.** When the selected Mailbox Connection's API supports
native scheduled delivery, the provider schedules the message. Microsoft Graph
deferred delivery (Outlook) and JMAP (`sendAt` / SMTP `FUTURERELEASE`) qualify.
The Gmail API, iCloud and plain IMAP/SMTP do not; those connections use device
claiming. A trusted device hands the message to the provider schedule and
records that handoff in Private Sync.

- Opening a provider-scheduled message pauses the provider schedule. Closing it
  resumes or replaces that schedule with the current content and due instant.
- If the provider cannot be reached on close, the message falls back to device
  claiming and shows "Not scheduled with Outlook yet". Device fallback may send
  only after the provider schedule is confirmed paused or cancelled; an
  unconfirmed pause is an unknown outcome, never permission to send.
- Cancel Schedule and Mailbox Connection removal cancel the provider schedule.

**Device claiming.** Without a provider schedule, the first available Trusted
Device that is due and eligible claims the item through Private Sync's
content-free Convex coordination, then delivers it. The claim reuses the
[ADR 0046](#adr-0046-coordinate-private-scheduled-send-on-trusted-devices)
**Scheduled Send Claim** and **Scheduled Delivery Authorization**:

- Exactly one revision-bound claim can advance an item toward provider handoff.
  The backend rejects early, stale-revision and duplicate claims. Editing,
  rescheduling, cancellation and an open editing session race atomically with
  pre-handoff claims. A device that loses the claim does not send.
- Provider handoff writes a durable fence that no other device may cross until
  the outcome is reconciled. An expired pre-handoff claim may pass to another
  device; a claim past that fence never does.
- Immediately before handoff, the claimant revalidates its Trusted Device
  Credential, Scheduled Delivery Authorization, Mailbox Authorization, the
  selected Mailbox Connection and the current revision.
- A message open at its due time waits until it is closed. The ordinary Undo
  Send Window applies after the claim and before handoff.

**Unknown outcomes.** When any device cannot tell whether the provider accepted
a send, it shows "Sending status unknown" with Check Sent and Send Now. Neither
that device nor another one resubmits automatically, preserving
[ADR 0016](#adr-0016-model-outbox-delivery-as-immutable-attempts).

**Retained boundaries.** Admission still requires the complete encrypted payload
and assets in Private Sync and durable Draft retirement; it fails closed while
offline or uncertain. Delivery is best effort at or after the due instant, and an
item more than 24 hours late needs attention instead of sending. A Scheduled Send
never silently changes its Mailbox Connection or Sending Identity. Provider
credentials and readable mail stay on trusted devices; the backend holds only the
content-free coordination record that ADR 0046 permits. A provider schedule
gives that provider the readable message before its due time, as provider-hosted
Drafts already do under
[ADR 0074](drafts.md#adr-0074-use-provider-hosted-drafts-for-cross-client-editing).

### Supersession and retained scope

This decision supersedes, for Scheduled Send only, the originating-device
delivery ownership in ADR 0062 and the replacement-scope note in ADR 0046 that
kept it. It also supersedes ADR 0046's choice of a product-owned Outbox item
rather than a provider-native timer. Immediate Send, the Undo Send Window and
every other queued Outbox delivery stay on their originating device under
ADR 0062. ADR 0062's atomic content-free send admission and uncertain-outcome
safety apply to both delivery paths.

### Consequences

- Scheduled delivery no longer depends on one device staying on, online and
  authorized, at the cost of a cross-device claim protocol and a provider
  schedule that must be paused, resumed and reconciled.
- Every provider adapter must report whether it supports native scheduled
  delivery; the default is device claiming.
- Microsoft and JMAP connections hold scheduled content with the provider until
  delivery, so another mail client of that account may see or change it.

### Status and qualification

This is an owner-approved target, not an implementation or qualification claim.
The launch specification and the issues above own the required journeys and
provider evidence.

## ADR 0016: Model Outbox delivery as immutable attempts

Offline and transiently failed Outbox messages will retry automatically with bounded exponential backoff, while authentication, policy, invalid-recipient, and other permanent failures stop for user action. Retries stop after 10 total attempts, including the initial delivery attempt, or seven days after the first delivery attempt, whichever comes first, and move the Outbox message to a terminal user-action state that records the last failure; an explicit user retry creates a new immutable attempt without changing the failed attempt. Every attempt has a stable idempotency key and immutable attempt record. After an ambiguous provider response, the client first reconciles delivery status with the provider using that key or the message identifier before retrying; it does not submit a duplicate delivery while the outcome remains unknown. SMTP transactions with an ambiguous response after DATA are not retried automatically because SMTP cannot provide this reconciliation guarantee; they require explicit user resolution. An atomic compare-and-swap claim serializes editing, cancellation, and provider handoff: an edit or cancellation that claims the pending attempt first prevents its dispatch, while a successful handoff claim makes that attempt immutable and requires edits or cancellation to wait for its terminal state. Editing an eligible message then creates a new immutable Outgoing Delivery Attempt instead of mutating an attempt already in flight. Actionable and failed attempts remain durable; the Apple app removes sent, cancelled, and superseded attempts in the same atomic write that records the terminal state, then returns the removed attempt to the caller in memory, except when a cancelled or superseded attempt still owns a provider draft requiring deletion. The Apple app owns that deferred cleanup and retains the attempt until provider-draft deletion completes. Product Account teardown in the Apple app owns account-wide Outbox cleanup and performs it before credentials or encryption keys are cleared. This accepts explicit delivery state and bounded attempt history to prevent ambiguous retries and accidental duplicate sends without retaining terminal message content indefinitely.

Each attempt also persists the provider-handoff deadline selected from the synchronized Undo Send preference when that attempt is created. Turning Undo Send off makes the attempt immediately eligible for provider handoff; 10-, 20-, and 30-second selections remain cancellable until their durable deadline, including across app restarts. Later preference changes affect only new or edited attempts. Attempts written before this field existed retain the legacy 10-second fallback.

Sign-out blocks and drains composer sends before account-wide Outbox cleanup. Account switching suspends old-account delivery tasks and completes Outbox cleanup before removing mailbox credentials; a cleanup failure restores the prior Product Account so its credentials remain available for provider-draft deletion.

Microsoft Graph Outbox attempts persist the immutable provider draft identifier after draft creation. Retryable delivery reuses the same draft through the attempt's stable extended-property identity. Editing, cancellation, permanent abandonment, Mailbox Connection removal, and Product Account cleanup delete the provider draft before discarding the local attempt or authorization; a deletion failure leaves the delivery outcome unchanged, retains encrypted device-local cleanup state, and retries without treating the message as ambiguously delivered. A missing provider draft is already clean because it may have been sent or removed independently.

## ADR 0054: Scope verified Sending Identities to Mail Profiles

Sending Identities are non-secret From-address definitions owned by exactly one Mailbox Connection and therefore one Mail Profile. Their definitions, verification state, and Profile default synchronize through the existing end-to-end encrypted Product Sync boundary. Provider credentials remain device-local. Existing primary addresses migrate as provider-confirmed identities, with the legacy Default Sending Connection choosing the initial default.

Gmail discovers only accepted Send As addresses through its authenticated provider API. Other adapters expose their primary address and let the provider honestly accept or reject a manually entered alias at send time. A manual alias becomes eligible only after a device-local self-addressed send succeeds and the locally generated one-time code is entered; neither value is sent to the product backend.

The composer persists the selected identity in Draft and Outbox state and includes its address in the provider-native From field. Replies and forwards select the authorized identity found in the receiving headers. If that identity, its connection, or its authorization is unavailable, Send fails closed until the user makes an explicit active-Profile choice. This prevents cross-Profile leakage and silent sender substitution while preserving provider-specific rejection behavior.

## ADR 0046: Coordinate private Scheduled Send on trusted devices

The original device-only scheduling design is superseded by [ADR 0076](#adr-0076-deliver-scheduled-sends-from-any-trusted-device-or-the-provider).
Retain the revision-bound claim and revocable device authorization for the
non-provider path. A reminder is not permission to send.

For coordination, the backend may retain only the Product Account, opaque
schedule ID, absolute instant, 24-hour deadline, expected encrypted revision,
wake ID, admission state, claim owner, generation, phase and timestamps,
compatible device-authorization generation and terminal or cleanup state.
Delete the record on delivery, cancellation, conversion to a reminder or account
deletion. A cancelled record, which holds no message content or recipient, stays
until its latest due time, and at least a day, so that a repeated admission
cannot revive it. Never expose provider credentials, outcome details or
authority to deliver to the product backend. Other prototype mechanics are
historical.
