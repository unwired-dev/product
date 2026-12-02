---
'@private-email/mail-core': minor
---

Drafts record whether their signature was edited or kept, and mail-core adds the rules for the From identity's signature: `withIdentitySignature`, `withEditedSignature`, `keepSignature` and `signatureChoice`. `withSender` now swaps an unedited signature for the new identity's. The mailbox list marks a connection whose signature cannot be read as `signatureUnreadable` (#3307).
