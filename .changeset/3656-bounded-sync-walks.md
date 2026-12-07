---
'@private-email/mail-core': patch
---

Private Sync stops a listing whose reply repeats a cursor or runs past 1,000 pages.
When Graph lists a folder again, Move to leaves it out and says some folders were
left out, and the history's folder walk ends cut short. The walk also ends cut
short at a continuation leaving its folder list or naming a page it already read,
past 10,000 folders or with lists left after 20,000 pages, and a walk saved by an
earlier release begins anew. A walk cut short keeps every downloaded folder, and
no folder leaves the history until a new walk completes (#3656).
