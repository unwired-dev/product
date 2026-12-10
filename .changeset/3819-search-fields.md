---
'@private-email/mobile': patch
'@private-email/macos': patch
'@private-email/mail-core': patch
'@private-email/localization': patch
---

Searching saved mail reads `from:`, `has:attachment`, `after:` and `before:` as Gmail does: they narrow the results by sender, attachment and day received in the device's time zone, and the other words match as before (#3819).
