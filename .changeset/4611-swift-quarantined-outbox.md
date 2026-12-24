---
'@private-email/apple': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

One Outbox message from a mailbox whose Mail Profile is not available no longer affects other mailboxes in the Swift clients. On Mac, Drafts and Outbox load again in every Mail Profile. On iPhone, iPad and Mac, invitations in other IMAP mailboxes can be answered again. Only that mailbox's messages are hidden until its Mail Profile is available again, and they stay stored (#4611).
