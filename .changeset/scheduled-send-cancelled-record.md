---
'@private-email/convex': patch
---

Cancelling a Scheduled Send deletes its record once its latest due time, before or after any rescheduling, has passed, and at least a day after cancelling. A rescheduled record stored before this version is kept for up to a year instead, because its earlier due times are unknown. Until then the record refuses a repeated admission, which used to report success although nothing was scheduled.
