---
'@private-email/convex': patch
---

Scheduled Send claim revalidation is a mutation, so a pre-handoff claim that expired is never reported as still held from a cached query result (#3809, #2523).
