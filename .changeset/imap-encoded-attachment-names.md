---
'@private-email/mail-core': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

An attachment in an IMAP message keeps its name when the sender encoded it, as most do for names outside ASCII, instead of showing **attachment** or raw encoded text. An inline file named only that way is listed too, even when its name cannot be decoded, and is not downloaded ahead of time.
