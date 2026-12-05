---
'@private-email/mail-core': patch
---

IMAP Inboxes of one connection can share their move receipts through the new `receipts` option (`createImapReceipts`), so a Pin follows its message through a move one Inbox answered while its cache was locked, or whose answer was still coming, and a later move another Inbox made first. An Inbox now hands no move receipt while a move of the connection waits for the server's answer (#2385, part of #2084).
