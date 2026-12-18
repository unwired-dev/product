---
'@private-email/mobile': patch
'@private-email/macos': patch
---

A push registration that fails while its mailbox watch is being renewed is tried again at the next check instead of waiting for the next renewal. In the Swift client, a failed push registration or background refresh request is made again when the app next opens. With error reporting on, the Swift client records a fixed code, and no mail content, when one of these requests, a new-mail alert, a Draft reminder or the badge is refused.
