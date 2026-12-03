---
'@private-email/mail-core': patch
'@private-email/mobile': patch
'@private-email/macos': patch
---

A Microsoft Graph `410 Gone` on a read outside a delta round now fails the synchronization for a later retry instead of leaving it stuck in Syncing. A tapped New Mail Notification that fails to open is logged, and later taps still open. Releasing a reader's message twice no longer releases the body another reader still holds, in Gmail, Microsoft and IMAP Inboxes (#3353).
