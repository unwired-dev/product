---
'@private-email/mail-core': patch
'@private-email/mobile': patch
'@private-email/macos': patch
---

The Swift clients now share Google and Apple sign-in, mailbox consent and
account removal with the existing credential vault. An interrupted removal
keeps mailbox access closed until the request is settled.
