---
'@private-email/macos': patch
'@private-email/mobile': patch
'@private-email/mail-core': patch
'@private-email/localization': patch
---

Removing a mailbox, connecting it again and removing it again while offline now removes it from your other devices too. Before you remove an IMAP mailbox, the app also says that changes still waiting for the mail server are deleted (#4914).
