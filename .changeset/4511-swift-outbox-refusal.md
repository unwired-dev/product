---
'@private-email/apple': patch
---

Stop the Swift Outbox from offering a Try Again that does nothing. When a Delete or Edit was refused while the Outbox could not be read, the notice named a message that was not in the list.
