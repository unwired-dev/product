---
'@private-email/mail-core': minor
---

A selection across Mailbox Connections (`@private-email/mail-core/bulk-selection`) offers only the changes every selected message takes, asks each connection's store once for its part without waiting for the others, and reports one outcome while every connection's latest notice is still its part, with one Undo only when every part offers one.
