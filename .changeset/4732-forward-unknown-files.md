---
'@private-email/mail-core': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

Do not forward a message while its attachment list is unknown. The forward left the files out without saying so.
