---
'@private-email/mail-core': minor
---

Drafts record whether their signature is unedited, edited or kept, a Draft without that record counting as edited, and mail-core adds the rules for the From identity's signature: `withSignedSender`, which swaps an unedited signature when From changes, `withIdentitySignature`, `withEditedSignature`, `keepSignature` and `signatureChoice`. The mailbox list marks a connection whose signature cannot be read as `signatureUnreadable`, saved Profile state that does not decode reads as unreadable instead of failing the registration, and the native vault adds `signatureIdentifiers` (#3307).
