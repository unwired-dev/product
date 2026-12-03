---
'@private-email/mobile': patch
'@private-email/macos': patch
---

Sending now refuses a sender or recipient address that holds a comma, semicolon,
quote, angle bracket or other character that would delimit or quote another
address, and IMAP setup and SMTP submission refuse the same addresses. IMAP
reads refuse folder names with control characters and zero message identifiers,
and every sent message and invitation response gets a full-length MIME boundary.
