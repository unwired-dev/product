---
'@private-email/convex': patch
---

The Gmail push webhook verifies Pub/Sub's OIDC bearer token: Google's signature, issuer, expiry, the `GMAIL_PUSH_AUDIENCE` audience and the `GMAIL_PUSH_SERVICE_ACCOUNT` service account. A push with any other `Authorization` header is refused. The query-string `GMAIL_PUSH_VERIFICATION_TOKEN` still admits a push without one until it is unset after the rollout (#3430).
