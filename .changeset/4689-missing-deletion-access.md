---
'@private-email/mail-core': patch
---

Turning error reporting on after an earlier installation's deletion access was lost clears that state, so the new installation can delete its own reports (#4689).
