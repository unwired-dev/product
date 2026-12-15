---
'@private-email/mobile': patch
'@private-email/macos': patch
---

The Swift clients now use the existing device vault for trusted-device approval,
Recovery Key entry and encrypted mailbox sync. A Profile move invalidates old
mailbox handles, and interrupted key rotation resumes from the saved proposal.
