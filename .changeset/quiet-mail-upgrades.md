---
'@private-email/mobile': patch
'@private-email/macos': patch
---

Only one app process can open local mail for writing. Startup pauses when another process owns the encrypted store, a required database key is missing, or a saved registration or mail document is incompatible.
