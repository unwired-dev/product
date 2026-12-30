---
'@private-email/macos': patch
'@private-email/mobile': patch
---

The Swift reader now asks before it opens a link whose address has an international domain that cannot be decoded, such as "xn--99999999.example". It opened such a link without a warning, even when the link showed another address (#4874).
