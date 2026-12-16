---
'@private-email/mail-core': patch
'@private-email/mobile': patch
'@private-email/macos': patch
---

The Swift engine handles invitation replies, confirmed unsubscribe requests,
attachment export and message printing for the Apple clients. Both maintained
clients preserve the unsubscribe retry window when reopening Swift mail.
