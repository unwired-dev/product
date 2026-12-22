---
'@private-email/apple': patch
---

Keep a message that the provider is known to have accepted in the Outbox until that answer is saved. Edit Draft, Try Again and Delete can no longer return or remove it in that time, so it cannot be sent twice.
