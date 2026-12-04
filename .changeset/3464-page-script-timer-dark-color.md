---
'@private-email/draft-editor': patch
'@private-email/mail-core': patch
---

The Draft editor page's inline script escapes `</script` and `<!--` in any case. A word picked from the completion bubble cancels a pick still waiting, so only the last one is applied. `formatStyleOf` shows a text color that is not `#rrggbb` in Dark's `text/primary` instead of looping forever, and its lightening toward white stops at white (#3464, part of #3357).
