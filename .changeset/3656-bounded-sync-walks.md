---
'@private-email/mail-core': patch
---

Private Sync stops a listing whose reply repeats a cursor or runs past 1,000 pages,
and Microsoft folder walks skip a folder Graph lists again. The history's folder
walk ends cut short on a continuation naming its own page or past 20,000 pages or
10,000 folders, and then keeps every downloaded folder (#3656).
