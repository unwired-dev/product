# Encrypted Product Sync and offline preferences

- [ADR 0001: End-to-end encrypted product sync](#adr-0001-end-to-end-encrypted-product-sync)
- [ADR 0019: Sync mail workflow preferences, not device state](#adr-0019-sync-mail-workflow-preferences-not-device-state)
- [ADR 0022: Save workflow preferences offline with explicit conflicts](#adr-0022-save-workflow-preferences-offline-with-explicit-conflicts)

## ADR 0001: End-to-end encrypted product sync

> For the replacement hosts, [ADR 0070](revocation.md#adr-0070-seal-key-rotations-to-each-remaining-trusted-device)
> supersedes removal's post-activation Recovery Key confirmation and the
> pending-rotation recovery/sign-out exceptions below. Removal confirms the
> proposed key before atomic activation; recovery changes in that transaction,
> and adoption acknowledgements do not gate commitment. Other recovery-publication,
> privacy, conflict and key-custody requirements remain in force.

> **Amendment — 2026-12-18 ([#4374](https://github.com/unwired-dev/product/issues/4374)):**
> in the Swift client, the person confirms a replacement Recovery Key before it is saved
> or published, where the text below publishes first and asks for acknowledgement after.
> Leaving before confirmation changes nothing, and a new key never replaces one stored
> after it was shown. A confirmed key is saved before the
> compare-and-set. While its request is unanswered, the same key is shown again and only
> the same wrapper is retried. A superseded key is never shown or retried.

> [ADR 0077](0077-remove-friction-that-privacy-does-not-require.md) adds an optional second recovery path: a copy of the Recovery Key in iCloud
> Keychain that the person chooses when setting up recovery and that never reaches
> the backend. Activating a Device Revocation deletes the copy. Backend-blind key custody and
> the Recovery Key itself remain in force.

An unacknowledged publication of the opaque Recovery Key wrapper leaves the corresponding Recovery Key and its exact encrypted wrapper identity in the device-only local Keychain and blocks sign-out across app launches until that matching key presentation is explicitly acknowledged. A rejected or superseded wrapper cannot make its preserved key appear current, and interactive sheet dismissal does not acknowledge the key.

The product uses its own account system and backend to sync product-owned email organization data across a user's Apple devices. We will make this sync end-to-end encrypted so the backend can transport and store synced data, but cannot read synced categories or message-category assignments. This preserves the privacy promise while accepting additional complexity in trusted device enrollment, account recovery, support, and sync conflict handling.

The first implementation slice stores Product Sync data in Convex only as opaque AES-GCM payload fields: nonce, ciphertext, authentication tag, schema version, key version, and an opaque payload identifier. The Apple client creates local account key material in Keychain, wraps that account key with a user-held Recovery Key, and can restore the account key only from that Recovery Key plus the wrapped account key payload. Product Account sign-in and backend account recovery do not produce decryptable Product Sync key material by themselves.

Recovery Key replacement requires recent Sign in with Apple authentication, enforced by an authenticated HTTP action that reads the validated raw Apple identity token before invoking a private mutation, and rewraps the existing account key with a newly generated Recovery Key. The client offers replacement even when the locally held Recovery Key is current, serializes replacement attempts, reveals, and sign-out per Product Account across active windows, refuses a new replacement while a prior key remains unacknowledged, saves the replacement locally before compare-and-set publishing the opaque wrapper, immediately restores the prior local material after a known compare-and-set rejection, and reconciles ambiguous transport failures against the authoritative wrapper. If both the write response and reconciliation read are lost, it retains the replacement and its exact wrapper identity as unverified device-local state without presenting the key as current. A later authoritative match makes the preserved key presentable, while an authoritative mismatch clears its stale marker so replacement can be retried safely; sign-out still refuses to discard that unverified replacement until the authoritative wrapper matches its exact current local Recovery Key material. Every post-network local write is fenced on the initiating Product Account session, so a replacement task cannot recreate key material after sign-out clears it. A current locally held Recovery Key can be shown again only after recent authentication, so a crash after publication cannot strand the sole user-held key. The backend and support personnel never receive the Recovery Key or decrypted account key.

When a device signs into an existing Product Account without local Product Sync key material, sign-in fetches the opaque recovery wrapper and requires the user to enter the matching Recovery Key instead of creating a new account key. Recovery completion refreshes Apple authentication before restoring local material and marking it initialized, so a delayed Recovery Key form cannot reuse an expired credential. A restarted Sign in with Apple flow retains the pending recovery response until the selected Product Account is known; switching accounts best-effort unregisters the abandoned Trusted Device with its original credential and persists a retry when remote cleanup fails. Creating replacement account keys for existing accounts would make encrypted payloads unreadable across devices and could overwrite data with ciphertext protected by the wrong key. Product Sync record-writing paths must therefore require existing local key material even when the target record does not exist; they never bootstrap replacement keys. Sign-out reconciles Product Sync key rotation before its Recovery Key guard. It normally verifies that the authoritative opaque recovery wrapper matches the current local Recovery Key material before preparing destructive local cleanup or deleting local Product Sync key material; while an authoritative rotation remains pending, the server-reported epoch must instead match the reconciled local key epoch exactly. An unacknowledged Recovery Key still blocks sign-out in either state, and accounts outside a matching pending rotation must complete backup of the exact current Recovery Key first. Sign-out refreshes identity tokens that cannot safely cover the cleanup window, and every provider and Trusted Device cleanup uses that refreshed credential. A rejected recovery precondition keeps the valid session signed in and surfaces the error in account settings. Concurrent sign-out requests share one operation so cleanup and final state publication run exactly once.

Mailbox Connection definitions and the Default Sending Connection share one versioned encrypted Product Sync snapshot. The client updates that snapshot with compare-and-set writes and retries against concurrent trusted-device changes. Remove Mailbox Connection Everywhere retains an encrypted connection-scoped tombstone instead of deleting the record outright. Ordinary migration and reconciliation never overwrite a tombstone, so a device that was offline during removal cannot resurrect the connection when it next synchronizes; only a new, successfully verified provider authorization may explicitly recreate it.

Product-owned Pins use separate opaque Product Sync records keyed by a digest of the Mailbox Connection and Stable Thread Identity. The encrypted payload retains the full connection-scoped Thread identity and a pinned or unpinned state; unpins remain as tombstones. Each change carries a device-monotonic timestamp with the Trusted Device identity as a deterministic tie-break, so a delayed older change cannot overwrite a newer state. Compare-and-set retries are isolated to one Thread, so concurrent changes cannot overwrite Pins belonging to unrelated Mailbox Connections.

An internal typed encrypted-record boundary sits beside the existing domain-specific Product Sync services so later migrations can proceed incrementally without changing backend payloads. The Apple client owns typed encoding, encryption, decryption, and explicitly permitted device-local ciphertext fallback. The Convex TypeScript side owns only account- and Trusted-Device-scoped opaque ciphertext records; it must never decode or persist Product Sync plaintext. This preserves the privacy boundary by keeping plaintext and decryption keys off the backend while allowing the transport schema to remain stable. Singleton and record-family handles accept only `Codable` and `Sendable` values, return opaque revisions, bind AES-GCM associated data to the exact record identifier, and require existing device-local key material for every write. Updates serialize by Product Account and record identifier across suspended network work while leaving distinct records concurrent; conditional conflicts reload the authoritative ciphertext and let domain policy write again, accept it, or throw. Retries are cancellation-aware and stop after five conditional writes. Family listing follows Convex cursors, exact reads use bounded concurrent batches, and fixed cache policies keep authoritative reads, permitted ciphertext fallback, invalidation-before-write, and refresh-after-commit ordering inside the boundary.

Mailbox Connections, their authorization-generation ledger, and Pins now use this boundary directly. The two Mailbox Connection singletons are read in one typed exact batch so provider-access serialization and cache-fallback ordering remain unchanged; the boundary refreshes the encrypted local snapshot only after domain generation floors have been applied. Pins use the typed record-family interface while retaining their existing opaque digest identifiers, logical clocks, deterministic Trusted Device tie-break, tombstones, and decrypted identity validation. These services own only domain reconciliation decisions; associated data, codecs, key lookup, transport calls, conditional-write retries, and ciphertext-cache mechanics remain inside the shared boundary.

Custom Categories use authoritative typed family records plus one profile-scoped encrypted normalized-name reservation index. Creates, renames, deletion tombstones, Mail Profile transfer copies, the reservation index, and the retained legacy primary-category mirror commit in one conditional Product Sync transaction, so competing Trusted Devices cannot claim the same normalized name and an ambiguous response can be retried safely. The reservation index serializes name changes without adding every retained Category record or tombstone to the transaction, keeping its record count bounded as history grows. Loading rebuilds a missing or malformed index, fails closed for malformed live Category records, and deterministically renames pre-index duplicate or System Category collisions with a Custom suffix without dropping a Category. The category service still owns background categorization-context invalidation and completes it before the boundary may write, but key lookup, associated data, encryption, transport access, and conflict retries remain boundary mechanics.

Notification Rules use a typed singleton with their existing identifier, schema, payload encoding, and device-only encrypted cache. Foreground reads always remain authoritative, and a foreground read still returns the authoritative rules when the encrypted cache cannot be refreshed. Background reads may use the cache only after the domain verifies the narrow expired-token and still-authorized Apple account condition; unrelated authentication, authorization, transport, decoding, and cancellation failures remain fail closed, and a background read that cannot refresh the encrypted cache also fails closed rather than proceeding without a background-eligible cache. The boundary clears the cache before a conditional write can contact Product Sync, leaves it empty after ambiguous failures, and refreshes it only from confirmed writes or authoritative conflicts, while the notification domain retains validation and the decision to surface a concurrent modification.

## ADR 0019: Sync mail workflow preferences, not device state

Mail-handling choices should follow the user across trusted devices, while choices constrained by one device should remain local. Inbox behavior, read-state rules, swipe assignments, compose behavior, signatures, templates, category configuration, global notification and category-eligibility settings, per-connection notification policies, and account-wide and per-connection read-receipt policies therefore use End-to-End Encrypted Product Sync. Appearance, operating-system notification permission and presentation, generic notification fallback, remote-content and download behavior, storage controls, diagnostics, and settings-navigation state remain device-local. Provider credentials continue to live only in each device's Keychain. This boundary preserves a consistent mail workflow without making hardware, operating-system permissions, network exposure, storage use, or secrets behave as portable account data.

Mail Workflow Preferences for Inbox presentation use the versioned `mail-workflow-preferences:inbox` singleton, scoped to the active Mail Profile when one exists. The trusted device persists its effective values and pending field edits locally, while only encrypted payloads cross Product Sync. Thread-list density, preview length, contact images, Category badges, attachment indicators, Important membership, and the three configurable Category Mail View slots are synchronized. Deleting or disabling a Category removes it from Important and any configurable slot without choosing a substitute. The current Mail View and selected mailbox are device-local; every new session starts in Unified Inbox with All Messages selected, as the approved Inbox frames show (owner decision of 2026-12-20, #4401).

Compose behavior uses the versioned `mail-workflow-preferences:compose` singleton. Undo Send duration, formatting-toolbar visibility, quoted-reply inclusion, and forwarded-attachment inclusion synchronize as encrypted workflow choices. Schema version 2 removes the former partial- or full-screen opening field and makes version 1 clients reject later writes instead of recreating that retired preference. Formatting-toolbar visibility controls only the toolbar controls; hiding it preserves Semantic Message Document formatting and does not switch the composer to plain text. Per-composer expansion is transient editor state, and operating-system spelling and correction settings remain device-local.

Reading behavior and Read Receipt policy use the separate versioned `mail-workflow-preferences:reading` singleton. It synchronizes message-open timing, optional mark-read behavior after replying or archive/delete, account-wide incoming and outgoing Read Receipt defaults, and sparse per-Mailbox Connection receipt overrides. Provider capabilities remain device-observed connection state rather than synchronized preference data; unsupported receipt controls stay visible and disabled instead of silently substituting another policy.

Swipe assignments use the versioned `mail-workflow-preferences:swipes` singleton. Leading and trailing edges each retain an ordered list of at most two actions, and the full-swipe choice is synchronized with them. A trusted device resolves each configured action against the affected message's current state and Mailbox Connection capabilities; unsupported actions are omitted without changing the meaning of the remaining assignments.

### Amendment — 2026-10-10: Catch Up seen state

For planned [Catch Up](../catch-up.md), per-message seen markers are durable
device-local state scoped to one Product Account and Mailbox Connection. They
survive relaunches, never synchronize, and are removed with the message's local
data, its Mailbox Connection or the Product Account. Each device retains its own
divider; another device initializes from the read-state baseline specified in
Catch Up. Scrolling changes only Catch Up seen state, never Message Read State.

This extends the device-local navigation-state boundary above: progress through
one device's timeline is not a portable mail-handling preference. It does not
change synchronized reading preferences or provider read state. The decision
panel for [PR #814](https://github.com/unwired-dev/product/pull/814) selected this
boundary with two matching votes (`claude-fable-5-1` and `gpt-6.1-sol`);
`gpt-6-astra` was pending when the majority was established.

### Amendment — 2026-10-10: Catch Up view choice

For planned [Catch Up](../catch-up.md), each device, and each Mac window,
remembers its own last list/chat choice; the choice never synchronizes. The list
is the default. This is device-local presentation state under the boundary
above, separate from synchronized Inbox presentation preferences. The product
owner confirmed this scope on
[PR #814](https://github.com/unwired-dev/product/pull/814).

### Amendment — 2026-12-08: Hidden Recipient Suggestions

The first field of `mail-workflow-preferences:compose` to ship is the set of
addresses a Mail Profile's Recent Recipient Suggestions leave out (**Don’t Suggest
This Address**, [#1733](https://github.com/unwired-dev/product/issues/1733)). It is
a workflow choice, so it synchronizes: one encrypted Private Sync record per Mail
Profile, kept on the device in its own encrypted file and merged field by field as
the Inbox and reading preferences are. Each address is its own timestamped field,
keyed by its lowercase address inside the sealed payload, never in a record
identifier or a diagnostic. Showing an address again writes `false` rather than
removing the field, so a device that has not yet heard of that cannot hide it
again. The record uses the same envelope schema version (1) as the other
preference records; the compose fields listed above join it as they ship.

A hidden address returns once Send, Send Now or a typed notification reply admits
a Draft to the Outbox with it in To, Cc or Bcc, on any device; an Undo Send does
not hide it again. The device suggests those recipients again at once, also
offline, by writing `false` over every hide it has stored before that admission,
in storage's order rather than by clock, stamped with the admission time or just
after that hide when the hide's stamp is at or after it. Once it has pulled the
Profile's latest record it does the same, stamped with the admission time, for a
hide another device made before the admission; if storage refuses the first write,
which is reported like any refused choice, only this second rule applies. A hide
made here since is stamped after each admission it follows, so it stands whatever
the clock says, and ordinary sends write nothing. As for every preference, choices
that two devices make before either hears of the other's go by their stamps. A
hide another device publishes after the admitting device's pull stands once that
device completes a pass without conflict for the Profile. Recipients waiting for
that pull are held in memory for the account that sent, so a relaunch before it
forgets them. Contacts suggestions and the address book are never changed.

## ADR 0022: Save workflow preferences offline with explicit conflicts

Device-local preferences always save offline, and Mail Workflow Preferences save locally while queuing encrypted Product Sync updates with visible pending state, except Notification Rules. Notification Rule saves require connectivity and follow their fail-closed contract: an uncertain remote write leaves no background-eligible rules cache. Changes to different fields merge automatically. When two devices change the same field from the same older revision, the product preserves both values for explicit user resolution instead of trusting wall-clock time, upload order, or device identity; signatures and templates may retain the competing value as a conflict copy. Security and provider operations require connectivity and never appear complete offline. This preserves offline usability without silently discarding user intent.

The Inbox preference slice implements this rule with an account-scoped local pending queue. Each pending field retains the value it was edited from. Synchronization adopts untouched remote fields, conditionally writes non-overlapping local fields, and turns a same-field divergence into a two-value conflict that the user resolves explicitly. Opening Inbox Settings without an edit does not create or overwrite a remote record, and foreground activation retries pending work.

The Compose preference slice uses the same account-scoped pending queue and field-level conflict contract. Compose Settings applies edits immediately from account-scoped local Compose preference state, retries encrypted Product Sync on foreground activation, merges non-overlapping changes, and presents same-field conflicts for explicit resolution.

The Reading preference slice uses the same field-level contract for global read-state behavior, global Read Receipt policies, and each per-connection override. Removing an override is itself a field edit whose synchronized value means “use the global policy,” so concurrent changes to a different connection or policy still merge without losing either device's intent. Opening Reading Settings without an edit performs no remote write, and foreground activation asks `ReadingPreferenceStore` to retry pending synchronization through `AccountView`.

The Swipe preference slice uses the same account-scoped local pending contract for the ordered leading actions, ordered trailing actions, and full-swipe toggle. A conflict on one edge preserves both complete ordered assignments, while changes to the other edge or the toggle continue to merge independently.

### Amendment — 2026-12-20: Mark as Read

For [#4443](https://github.com/unwired-dev/product/issues/4443) the owner approved
one exception to explicit conflict resolution. When devices independently change
the same Mail Profile's **Mark as Read** timing, the later timestamp wins. At
equal timestamps the lexicographically greater JSON-encoded choice wins, as in
the maintained clients. This keeps all three clients in agreement regardless of
which device publishes first, at the cost of letting clock skew decide between
offline choices. The exception applies only to `markRead` in the reading record.
All other conflict rules, including those for Read Receipts, stay in force.
