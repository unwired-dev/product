---
'@private-email/apple': patch
'@private-email/macos': patch
---

One Outbox message from a mailbox whose Mail Profile is not available no longer stops Drafts and Outbox from loading in every Mail Profile of the Swift Mac client. Only that mailbox's messages are hidden until its Mail Profile is available again, and they stay stored (#4611).
