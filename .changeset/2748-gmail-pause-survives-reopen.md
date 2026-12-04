---
'@private-email/mail-core': patch
---

A Gmail connection paused until the time Gmail named keeps that time when its Inbox closes, as when the Product Sign-In cannot be confirmed. A Try Again that succeeds before the time no longer verifies or synchronizes that connection: its Inbox reopens from its cache, still paused, and verifies and synchronizes at the time. Removing the connection, or authorization it needs again, ends the pause. The Inbox store takes the kept pause as `keptPause` and reports its own through `pause()` (#2748).
