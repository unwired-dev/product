---
'@private-email/mail-core': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

A message's remote images stay within its 20-image limit after a rich view fails while its remote images are still loading. The loader no longer counts a released image twice, which let the message show remote images beyond the room its inline images leave (#3653).
