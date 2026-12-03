---
'@private-email/convex': patch
---

Error reporting delivery leases expire after 31 minutes, so a capture request
that never settled no longer blocks the installation's later captures or report
deletion. Deletion polling backs off from one minute to one hour. When no vendor
profile appears within a day of the request, deletion completes and background
polling stops, instead of polling every minute forever (#3334).
