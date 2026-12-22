---
'@private-email/macos': patch
---

The Swift Mac Inbox now shows which mailbox and message need attention when a change stops. Retry checks the provider again. Discard restores a message moved between mailboxes and leaves any copy already at the destination. An unconfirmed IMAP move stays blocked if the server cannot verify it.
