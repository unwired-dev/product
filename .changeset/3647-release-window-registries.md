---
'@private-email/mobile': patch
'@private-email/macos': patch
---

Closing a Mac window now also forgets the Mail Profile and place it kept for
restoring that window, and a released Error Reporting store invalidates its
network session, so neither stays in memory for the rest of the session (#3647).
