---
'@private-email/convex': patch
---

A Microsoft Graph notification for a replacement subscription that is rolled back, or never confirmed, no longer blocks later wakeups of the active subscription. Rolling back also delivers a wakeup that the replacement's notification had replaced. A request or a later notification for the replacement also no longer discards or repeats the active subscription's pending wakeup.
