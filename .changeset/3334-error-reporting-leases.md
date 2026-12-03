---
'@private-email/convex': patch
---

Error reporting delivery leases expire after 31 minutes, so a capture request
that never settled no longer blocks the installation's later captures or report
deletion. Deletion polling backs off from one minute to one hour, and while no
vendor profile has appeared it stops after about a day instead of polling every
minute forever; the deletion stays pending and status requests keep checking
(#3334).
