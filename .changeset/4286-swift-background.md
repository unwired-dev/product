---
'@private-email/mobile': patch
'@private-email/macos': patch
---

The Swift clients share Inbox refresh, notification and Send Reminder decisions. The Outbox keeps its Undo deadline when mobile background time ends and can continue after the last Mac window closes.
