---
'@private-email/macos': patch
'@private-email/mobile': patch
'@private-email/mail-core': patch
'@private-email/localization': patch
---

On the Mac, a Recent recipient suggestion's context menu offers Don’t Suggest
This Address, which hides it in that Mail Profile's Recent suggestions on every
Trusted Device, and Copy Address. Sending a message to a hidden address, from any
device, suggests it again (#3732, #1733).
