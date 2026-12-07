---
'@private-email/convex': patch
---

A Microsoft Graph wakeup counts each claimed delivery as an attempt, so one whose delivery never reports back ends after the maximum attempts instead of being claimed again by its lease every 5 minutes (#3657).
