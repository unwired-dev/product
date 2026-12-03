---
'@private-email/convex': patch
---

Scheduled Send stops once Product Account deletion begins: delivery claims, handoff, revalidation, release and completion fail with `PRODUCT_ACCOUNT_DELETED`, and background wakeups claim no further devices and stop retrying, when the account is missing, its data is being deleted, its sign-in was revoked for deletion, or it is tombstoned (#3333).
