---
'@private-email/apple': patch
---

Retry in Settings › Signatures saves the signature that did not save, instead of only hiding the message. If another device changed the signature meanwhile, its version is shown first. On Mac, changing the preview length waits while another change is saved instead of failing.
