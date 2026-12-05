---
'@private-email/mobile': patch
'@private-email/mail-core': patch
---

iPhone and iPad Settings › Signatures keeps taking keys while the account is verified in the background. A verification that started mid-word used to end the edit and store the signature typed so far (#3562, #2934). Signature saves now run in the order they were made, also across identities, and a refused save keeps text typed since.
