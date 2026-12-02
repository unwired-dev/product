---
'@private-email/mail-core': minor
---

Drafts record whether their signature was edited or kept, and mail-core adds the rules for the From identity's signature: `withSignedSender`, which swaps an unedited signature when From changes, `withIdentitySignature`, `withEditedSignature`, `keepSignature` and `signatureChoice`. The mailbox list marks a connection whose signature cannot be read as `signatureUnreadable` (#3307).
