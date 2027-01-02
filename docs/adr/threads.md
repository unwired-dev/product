# Pins, snooze, muting and follow-up

- [ADR 0023: Pin Threads instead of messages](#adr-0023-pin-threads-instead-of-messages)
- [ADR 0050: Keep Thread Snooze out of provider state](#adr-0050-keep-thread-snooze-out-of-provider-state)
- [ADR 0051: Synchronize Muted Threads as product state](#adr-0051-synchronize-muted-threads-as-product-state)
- [ADR 0051: Keep Follow-Up Nudges private and device-delivered](#adr-0051-keep-follow-up-nudges-private-and-device-delivered)

## ADR 0023: Pin Threads instead of messages

Pins identify mailbox-scoped Threads through Stable Thread Identity rather than individual messages, trading message-level precision for conversation-level continuity in the unified pinned view and reader toolbar. Legacy message Pins migrate idempotently to their containing Thread and are removed only after the Thread Pin is durably synchronized. When later IMAP backfill joins previously separate RFC thread components, the device writes the canonical root Thread Pin before removing aliases for the merged component identities; concurrent aliases merge into one canonical Pin. The migration retains a durable alias redirect from every former component identity to that canonical identity. A write through an alias first follows its redirect, then merges its Pin state into the canonical record, so an offline device that has not observed the expanded graph cannot recreate an orphaned Pin. Pinning makes the Thread's non-Spam, non-Trash body text eligible for bounded encrypted prefetch while attachments remain on demand and the device cache limit still wins.

Thread-Pin migration uses a new Product Sync namespace and a synchronized minimum-client generation. Updated devices dual-write the legacy message Pin and Thread Pin until every trusted device acknowledges the generation or is revoked; only then may they retire legacy records.

## ADR 0050: Keep Thread Snooze out of provider state

Thread Snooze is a Profile-scoped product presentation rule, not a Provider Mail Action. The client stores an opaque record per Stable Thread Identity through End-to-End Encrypted Product Sync, including the absolute due instant, if it has one, the message anchor used to detect later arrivals, and the Trusted Device that owns any Return-to-Attention request. Reschedule and cancel changes converge through the same record family and tombstones; a newer message ends the Snooze before its due instant.

Amended 2027-01-02 ([#851](https://github.com/unwired-dev/product/issues/851)): a Snooze can end on a reply instead of a time. Until Someone Replies stores no due instant, so only a newer message in the Thread or Unsnooze ends it. It has no Return-to-Attention request of its own: the reply notifies as any new message does.

The mailbox projection hides an active Snooze from ordinary Inbox while retaining it in Snoozed, All Mail, and Profile-scoped search. It never changes provider folders, roles, labels, flags, archive state, or deletion state. This keeps reversible product organization independent of provider semantics and makes offline restart depend only on encrypted Product Sync plus locally observed metadata.

Return-to-Attention defaults on per Profile but does not bypass interruption policy. Only the current owner device may present it, and Quiet, Profile Lock, OS notification authorization, and lock-screen content policy may suppress it or replace message content with a generic notification.

Cancellation tombstones are intentionally retained without compaction. The current Product Sync transport exposes no causal convergence boundary that can prove every trusted device has observed a tombstone; deleting one earlier could let an offline device resurrect the Snooze. Bounded compaction is postponed until the transport provides that acknowledgement boundary.

## ADR 0051: Synchronize Muted Threads as product state

Muted Threads are Profile-scoped Product Sync records keyed by Mailbox Connection and Stable Thread Identity. Their encrypted payload retains one stable provider-message anchor so a device can repair the mute when provider or RFC rethreading changes the current Thread identity. A durable redirect makes writes through an older identity converge on the repaired identity.

Mute and Unmute update local state immediately and retain an encrypted pending mutation while offline. Concurrent changes resolve by logical timestamp and Trusted Device identity. New replies do not change the record. Settings exposes the current Profile's records so every mute remains inspectable and reversible.

Convex receives only an opaque encrypted payload and an opaque identifier digest. Provider Thread identifiers, subjects, and anchor Message identifiers never cross the device boundary in plaintext. Redirect records are durable and additive; repeated rethreading therefore accumulates a bounded record per former Thread identity. This initial design accepts that growth because the records are small and preserve convergence across offline devices; a future cleanup must retain redirects until every Trusted Device can no longer write through the former identity.

Muting is deliberately outside Provider Mail Actions. It does not hide a Thread, alter unread state, or mutate provider labels, folders, flags, or notification settings. Notification delivery checks authoritative Product Sync state before claiming a notification receipt and again after notification authorization, closing the race where another device mutes a Thread during delivery preparation. The reader applies the same state to proactive Calendar and Unsubscribe suggestions.

## ADR 0051: Keep Follow-Up Nudges private and device-delivered

A Follow-Up Nudge is Profile-scoped product state for revisiting a sent Thread, not a Provider Mail Action and not a Read Receipt. The client creates one only after direct scheduling or explicit acceptance of an on-device suggestion. It never drafts, modifies, or sends a follow-up message.

Each active nudge is stored as an opaque End-to-End Encrypted Product Sync record keyed by Stable Thread Identity. The encrypted payload contains the due instant, sent-message anchor, messages already observed when the nudge was created, the normalized authorized Sending Identity set, and the Trusted Device that owns the Return-to-Attention request. Cancellation uses a retained tombstone, and same-entity changes converge by the existing deterministic record-family contract.

Reply detection runs on trusted devices against locally observed metadata. A new message in the anchored Thread cancels the nudge only when it was not present at creation, is not provider Sent state, and its sender is outside the recorded authorized identity set. This keeps aliases from cancelling their own nudge and does not treat Read Receipt state as reply evidence.

The due state remains visible until a reply or explicit cancellation. Notification denial, Quiet, Profile Lock, or privacy policy can suppress the interruption without completing the nudge. Only the current owner device may deliver a notification, and lock-screen content follows the existing device-local presentation preference.

Older clients ignore the additive Follow-Up record prefix. They cannot erase the encrypted nudge by reading or rewriting older Product Sync record families, while compatible devices continue to converge and preserve overdue state offline.
