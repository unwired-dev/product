---
'@private-email/mail-core': patch
---

When creating, renaming, restyling or removing a Mail Profile, or moving a connection to another Profile, saves the change and then fails, such as on the read of the registration that follows, the store reads the registration again and reports the failure with the state storage holds. Before, it kept the snapshot from before the change, so a connection moved into a Profile that hides it could still post New Mail Notifications under its old Profile (#2632).
