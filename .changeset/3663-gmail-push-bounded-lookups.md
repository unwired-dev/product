---
'@private-email/convex': patch
---

A Gmail push verifies pending routes by reading only the routes with a pending verification, its recipient lookup reads at most 100 of the digest's verified routes, newest first, and the schema drops five indexes no function read (#3663).
