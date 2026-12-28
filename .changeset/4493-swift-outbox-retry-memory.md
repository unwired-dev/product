---
'@private-email/apple': patch
---

Free the memory that the Swift Outbox kept for every message sent with Try Again. It held the text of the original and the new attempt until the account closed.
