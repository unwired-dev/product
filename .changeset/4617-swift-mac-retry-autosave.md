---
'@private-email/apple': patch
---

In the Swift Mac app, an open Draft whose autosave failed, for example because storage was locked, is saved for recovery again when the app becomes active. Before, the last edits waited for more typing and were lost if the app stopped first.
