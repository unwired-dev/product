---
'@private-email/mobile': patch
'@private-email/macos': patch
---

Sign-in, device and sync calls to the Unwired backend no longer keep cookies or cached responses,
never follow a redirect, and fail on a reply larger than 40 MiB. Verifying a
Gmail authorization reads its profile the same way, bounded to 1 MiB.
