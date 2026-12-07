---
'@private-email/mail-core': patch
---

Private Sync stops a listing whose reply repeats a cursor or runs past 1,000 pages,
and Microsoft folder walks finish when Graph lists a folder again, as its own
folder or through a repeated continuation; the history's folder walk stops at
10,000 folders (#3656).
