---
'@private-email/mobile': patch
'@private-email/macos': patch
---

The Swift port adds vault-backed trusted-device approval,
Recovery Key entry and encrypted mailbox sync. A Profile move invalidates old
mailbox handles, and interrupted key rotation resumes from the saved proposal.
This change enables no new UI or rollout in the maintained clients.
