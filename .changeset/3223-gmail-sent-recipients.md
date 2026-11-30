---
'@private-email/mail-core': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

Gmail messages labelled `SENT` keep the addresses in their To, Cc and Bcc in the device's encrypted mailbox cache, for a later automatic choice of From. Nothing is shown yet, and Sent mail saved before this change is not listed again (#3223).
