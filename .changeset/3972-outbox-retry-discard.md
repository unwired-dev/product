---
'@private-email/mail-core': patch
---

Outbox: `outbox.retry` sends a failed message again as a new attempt (Try Again), and `outbox.discard` deletes it (Delete), for the Outbox reader to offer.
