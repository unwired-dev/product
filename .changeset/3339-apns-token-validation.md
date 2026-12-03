---
'@private-email/convex': patch
---

The push relay registers an APNs device token only when it is 1 to 256 hexadecimal digits, and stores it lowercase, so a token can no longer change the APNs request path. A device whose wakeup APNs refuses with `400 BadDeviceToken` or `400 DeviceTokenNotForTopic` now loses its push route as it does after `410`, and a Scheduled Send wakeup whose every device token APNs rejected this way is no longer retried every minute until its deadline (#3339).
