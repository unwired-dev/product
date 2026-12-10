---
'@private-email/localization': patch
'@private-email/macos': patch
'@private-email/mail-core': patch
---

On the Mac, Control-clicking a recipient token offers **Remove “kestrel.studio” Recipients…** for that token's domain. A sheet first lists every address on the Draft at that domain with its field; **Remove** takes them all out of To, Cc and Bcc as one edit that Undo restores, and Cancel changes nothing (#3779).
