---
'@private-email/mail-core': patch
---

`savedThreadMail` leaves out every message Graph reports as a draft, in any folder, and a saved Microsoft folder's row once that folder's history recorded it leaving (#3556).
