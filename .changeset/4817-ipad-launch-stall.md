---
'@private-email/apple': patch
---

The Swift iPad app builds the list and reader first, then adds the search bar and any visible sidebar, so launching it blocks the main thread for less time (#4817).
