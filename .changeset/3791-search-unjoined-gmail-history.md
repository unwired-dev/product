---
'@private-email/mobile': patch
'@private-email/macos': patch
'@private-email/mail-core': patch
---

Searching a Gmail view also finds the saved mail its list cannot show yet while the history download is paused or being replaced: mail returned to the view that is older than the history read so far, and pages a new pass already saved. The list leaves them out again once the query is cleared (#3791).
