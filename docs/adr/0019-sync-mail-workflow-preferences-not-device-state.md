# Sync mail workflow preferences, not device state

Mail-handling choices should follow the user across trusted devices, while choices constrained by one device should remain local. Inbox behavior, read-state rules, swipe assignments, compose behavior, signatures, templates, category configuration, global notification and category-eligibility settings, per-connection notification policies, and account-wide and per-connection read-receipt policies therefore use End-to-End Encrypted Product Sync. Appearance, operating-system notification permission and presentation, generic notification fallback, remote-content and download behavior, storage controls, diagnostics, and settings-navigation state remain device-local. Provider credentials continue to live only in each device's Keychain. This boundary preserves a consistent mail workflow without making hardware, operating-system permissions, network exposure, storage use, or secrets behave as portable account data.

Mail Workflow Preferences for Inbox presentation use the versioned `mail-workflow-preferences:inbox` singleton, scoped to the active Mail Profile when one exists. The trusted device persists its effective values and pending field edits locally, while only encrypted payloads cross Product Sync. Thread-list density, preview length, contact images, Category badges, attachment indicators, Important membership, and the three configurable Category Mail View slots are synchronized. Deleting or disabling a Category removes it from Important and any configurable slot without choosing a substitute. The current Mail View and selected mailbox are device-local; every new session starts in Unified Inbox with Important selected.

Compose behavior uses the versioned `mail-workflow-preferences:compose` singleton. Undo Send duration, formatting-toolbar visibility, quoted-reply inclusion, and forwarded-attachment inclusion synchronize as encrypted workflow choices. Schema version 2 removes the former partial- or full-screen opening field and makes version 1 clients reject later writes instead of recreating that retired preference. Formatting-toolbar visibility controls only the toolbar controls; hiding it preserves Semantic Message Document formatting and does not switch the composer to plain text. Per-composer expansion is transient editor state, and operating-system spelling and correction settings remain device-local.

Reading behavior and Read Receipt policy use the separate versioned `mail-workflow-preferences:reading` singleton. It synchronizes message-open timing, optional mark-read behavior after replying or archive/delete, account-wide incoming and outgoing Read Receipt defaults, and sparse per-Mailbox Connection receipt overrides. Provider capabilities remain device-observed connection state rather than synchronized preference data; unsupported receipt controls stay visible and disabled instead of silently substituting another policy.

Swipe assignments use the versioned `mail-workflow-preferences:swipes` singleton. Leading and trailing edges each retain an ordered list of at most two actions, and the full-swipe choice is synchronized with them. A trusted device resolves each configured action against the affected message's current state and Mailbox Connection capabilities; unsupported actions are omitted without changing the meaning of the remaining assignments.

## Amendment — 2026-10-10: Catch Up seen state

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

## Amendment — 2026-10-10: Catch Up view choice

For planned [Catch Up](../catch-up.md), each device, and each Mac window,
remembers its own last list/chat choice; the choice never synchronizes. The list
is the default. This is device-local presentation state under the boundary
above, separate from synchronized Inbox presentation preferences. The product
owner confirmed this scope on
[PR #814](https://github.com/unwired-dev/product/pull/814).

## Amendment — 2026-12-08: Hidden Recipient Suggestions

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
