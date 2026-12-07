---
'@private-email/convex': patch
---

Product Account deletion removes up to 50 mail routes with their Microsoft Graph wakeup states, and up to 50 Trusted Devices with their push heartbeats, in each batch instead of one route or one device's heartbeats at a time, so an account with many mail routes is deleted within its deletion request. A failed background deletion batch now logs an allow-listed diagnostic of its cause (#3666).
