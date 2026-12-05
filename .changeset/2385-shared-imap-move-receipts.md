---
'@private-email/mail-core': patch
---

IMAP Inboxes of one connection share their move receipts through the new `receipts` option (`createImapReceipts`), and `createMailboxes` keeps them for the connection's owner across an authorization gap, so a Pin follows its message through a move one Inbox answered while its cache was locked, or whose answer came after its Inbox closed, and a later move another Inbox made first. No move receipt is handed while a move of the connection waits for the server's answer (#2385, part of #2084).
