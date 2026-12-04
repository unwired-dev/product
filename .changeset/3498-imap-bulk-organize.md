---
'@private-email/mail-core': minor
---

IMAP stores make one organizing change to several messages at once, each saved as its own pending change in order, with one notice and one Undo that withdraws the moves the server has not received and moves back the ones it applied.
