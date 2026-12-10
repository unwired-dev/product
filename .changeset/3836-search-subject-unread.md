---
'@private-email/mobile': patch
'@private-email/macos': patch
'@private-email/mail-core': patch
---

Searching saved mail reads `subject:` and `is:unread` as Gmail does: they narrow the results to mail whose subject holds the text, or to unread mail, and the other words match as before (#3836).
