---
'@private-email/convex': patch
---

Cancelling a Scheduled Send deletes its record once its due time has passed, and at least a day after cancelling. Until then the record refuses a repeated admission, which used to report success although nothing was scheduled.
