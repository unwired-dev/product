---
'@private-email/mobile': patch
'@private-email/macos': patch
'@private-email/mail-core': patch
---

IMAP's online search now reads `from:`, `after:`, `before:` and `has:attachment`: the first three reach the mail server as its own `FROM`, `SINCE` and `BEFORE` search keys, and `has:attachment` keeps the matches the row marks with an attachment, so mail server results narrow by sender, day received and attachment. Unlike the saved search, dates are read by the server's clock rather than the device's time zone, and a year before 1900 or after 2500 stays search text (#3845).
