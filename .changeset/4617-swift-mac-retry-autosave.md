---
'@private-email/apple': patch
---

In the Swift Mac app, an open Draft whose autosave failed, for example because storage was locked, tries the autosave again when the app becomes active, unless another window's text of that Draft is waiting for recovery. Before, nothing tried again until more typing, so the last edits were lost if the app stopped first.
