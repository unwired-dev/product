---
'@private-email/apple': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

Remove a revoked device's account as soon as the Outbox checks its mailbox in the Swift clients, even while Drafts are synchronizing. That overlap could skip the check until a later retry and delay a queued message by 30 seconds.
