---
'@private-email/apple': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

In the Swift clients, a Send Reminder no longer notifies under a Mail Profile that no longer owns the Draft's mailbox, which could show the Draft during its current Profile's quiet hours (#4490).
