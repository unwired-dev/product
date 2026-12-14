---
'@private-email/mail-core': patch
---

IMAP history now removes messages deleted from an already checked batch when the server reports a further drop in the message count during the check (#4202).
