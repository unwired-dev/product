---
'@private-email/mail-core': patch
---

Private Sync stops a listing whose reply repeats a cursor or runs past 1,000 pages.
Microsoft folder lists end when Graph lists a folder again, and the history's folder
walk also ends at a continuation it already followed, past 10,000 folders or with
lists left after 20,000 pages. A listing ended this way keeps every downloaded
folder, and no folder leaves the history until a new walk completes (#3656).
