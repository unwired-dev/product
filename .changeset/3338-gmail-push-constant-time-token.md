---
'@private-email/convex': patch
---

The Gmail push webhook compares its verification token in constant time, by SHA-256 digest, and still refuses every request while no token is configured.
