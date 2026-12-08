---
'@private-email/convex': patch
---

A Microsoft Graph webhook request enqueues all of its notifications for the route in one mutation instead of one per notification, and that mutation refuses more than the 100 notifications one request may carry (#3695).
