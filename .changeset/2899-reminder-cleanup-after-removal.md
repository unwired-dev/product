---
'@private-email/mail-core': patch
---

A Send Reminder whose Draft was sent or discarded is now removed even when the app stopped before removing it or storage refused the removal: a device that no longer lists the Draft removes it when it set the reminder or holds the Draft's removal, and Private Sync removes it on the account's other Trusted Devices. The Drafts store gains `removed(id)` (#2899).
