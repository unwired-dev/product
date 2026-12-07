---
'@private-email/mobile': patch
'@private-email/macos': patch
---

A badge count that is NaN, infinite or too large is refused instead of stopping the app, and the Mac composer refuses a character index it cannot convert instead of casting it (#3643).
