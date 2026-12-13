---
'@private-email/mail-core': patch
---

Stop reading downloaded IMAP history when the last window ends its search of a folder. A late read can no longer supply results to a new search of the same folder.
