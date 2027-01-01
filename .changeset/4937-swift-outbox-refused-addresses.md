---
'@private-email/apple': patch
---

Send from an IMAP mailbox no longer leaves a message in the Outbox forever when the app cannot send to one of its addresses, such as one with a very long name. The message stays open, and the address is marked.
