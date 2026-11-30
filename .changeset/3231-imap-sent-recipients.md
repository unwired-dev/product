---
'@private-email/mail-core': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

IMAP messages in the folder the server marks `\Sent` keep the addresses in their To, Cc and Bcc in the device's encrypted mailbox cache, as Gmail's Sent mail does, for a later automatic choice of From. Nothing is shown yet, and Sent mail saved before this change is not listed again (#3231).
