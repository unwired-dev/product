---
'@private-email/apple': patch
'@private-email/macos': patch
'@private-email/mail-core': patch
'@private-email/mobile': patch
---

Keep a message out of an IMAP history page that did not ask for it. When another client changed a message's flags during the download, the history could save that message twice, once without its sender and subject. One such change no longer makes a read fail or lose the Thread and attachment details of its messages.
