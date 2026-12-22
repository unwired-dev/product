---
'@private-email/apple': patch
---

Keep a message that the provider is known to have accepted in the Outbox until that answer is saved. While the app keeps running, Edit Draft, Try Again and Delete can no longer return or remove it in that time, so they cannot cause a second send. After a restart the app checks Sent again, and a message it cannot find there still offers these actions with a warning.
