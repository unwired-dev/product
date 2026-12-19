---
'@private-email/mobile': patch
'@private-email/macos': patch
---

In the Swift client, Draft, Thread, mailbox connection and IMAP session identifiers now have their own types, so one cannot be passed where another is expected. Stored documents and Private Sync records keep their format.
