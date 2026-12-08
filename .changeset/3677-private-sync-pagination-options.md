---
'@private-email/convex': patch
'@private-email/contracts': patch
---

The Private Sync listing passes a caller's row, byte and end-cursor limits to Convex and returns Convex's whole page result, including `pageStatus` and `splitCursor`; without an end cursor, a non-finite page size reads one page of at most 100 payloads (#3677).
