---
'@private-email/mail-core': patch
---

Undo of an IMAP move made offline now withdraws it even when a reconnecting refresh had
already chosen that move to send, instead of letting the move reach the server and leaving
the message where it went.
