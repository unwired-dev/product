---
'@private-email/apple': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

In the Swift clients, To, Cc and Bcc no longer keep an address after it becomes a recipient, so adding a second address no longer shows a false "Already added". On iPhone and iPad, Return after an address keeps the keyboard open for the next one (#4601).
