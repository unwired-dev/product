---
'@private-email/mail-core': patch
'@private-email/mobile': patch
'@private-email/macos': patch
---

IMAP envelope reads now also fetch each message's References field and return its Message-ID, In-Reply-To and first References id. mail-core names a listed IMAP message's Thread from them, the first References id, else the In-Reply-To, else its own Message-ID, and `threadRows` groups IMAP mail of one connection by it, across folders. A References field larger than the header budget is skipped rather than stalling the folder. A message naming no valid RFC 5322 id, or cached before Threads were kept, stays a row of its own; Pins stay on their message (#3326).
