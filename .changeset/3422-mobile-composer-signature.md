---
'@private-email/mail-core': patch
'@private-email/mobile': patch
---

iPhone and iPad composer: new messages, replies and forwards start with the sender's signature, shown apart from the body under "Signature for {address}" or "Edited signature". A From change swaps an unedited signature, offers Replace or Remove Signature and Keep Edited Signature for an edited one, and a signature that cannot be read shows a warning with Try Again. mail-core now holds the signature area, From-change offer and banner-history rules both composers use.
