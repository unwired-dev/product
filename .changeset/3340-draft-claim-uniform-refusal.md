---
'@private-email/convex': patch
---

A Draft delivery claim checks the Trusted Device credential before anything else, so a wrong or malformed credential, or a device of another account, gets the same `TRUSTED_DEVICE_RECONNECT_REQUIRED` refusal whether the named device is active, revoked or absent. Only a revoked device presenting its own credential still learns `TRUSTED_DEVICE_REVOKED`; a signed-out device is now told to reconnect (#3340).
