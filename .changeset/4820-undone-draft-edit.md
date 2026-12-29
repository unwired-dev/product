---
'@private-email/apple': patch
---

The Swift app no longer offers a Draft edit you undid as an unsaved message after a restart. This could happen when the device locked while the edit was first saved for recovery, or on the Mac when storage refused to remove it (#4820).
