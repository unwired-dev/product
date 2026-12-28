---
'@private-email/apple': patch
---

In the Swift Mac app, an open Draft whose autosave failed, for example because storage was locked, tries the autosave again when the app becomes active, unless another autosave of it is pending. The edits can be recovered once an autosave succeeds. Before, nothing tried again until more typing, so the last edits were lost if the app stopped first.
