---
'@private-email/mail-core': patch
---

`savedThreadMail` leaves out every message Graph reports as a draft, in any folder, and a saved Microsoft folder's row once that folder's history recorded it leaving, or dropped the folder, which marks the cached row `left` until the folder's own next read, or last saw it as a draft; a move Graph confirms is recorded in its destination folder's history, keeping a known draft mark (#3556).
