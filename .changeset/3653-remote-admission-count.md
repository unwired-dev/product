---
'@private-email/mail-core': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

A message's remote images stay within its 20-image limit when a rich view fails while its remote images are still loading. The loader now counts a message's remote images from the ones it retains, so an image released or reserved twice can no longer push the count below or above what is actually held (#3653).
