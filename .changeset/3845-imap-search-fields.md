---
'@private-email/mobile': patch
'@private-email/macos': patch
'@private-email/mail-core': patch
---

IMAP's online search reads `from:`, `after:`, `before:` and `has:attachment` as the saved search does: the first three reach the mail server as its own `FROM`, `SINCE` and `BEFORE` search keys, and `has:attachment` keeps the matches the row marks with an attachment, so mail server results narrow by sender, day received and attachment (#3845).
