---
'@private-email/mail-core': patch
---

A Send Reminder whose Draft was sent or discarded is now removed even when the app stopped before removing it or storage refused the removal: the device that set it removes it once its Drafts no longer list the Draft, and Private Sync removes it on the account's other Trusted Devices (#2899).
