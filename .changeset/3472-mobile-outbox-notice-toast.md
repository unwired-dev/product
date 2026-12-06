---
'@private-email/mobile': patch
'@private-email/macos': patch
'@private-email/mail-core': minor
---

On iPhone and iPad, a send of the shown Mail Profile that is refused or whose
outcome becomes unknown shows a toast, "Message wasn’t sent" or "Sending status
unknown", with View in Outbox. Mail-core's `outboxNotices` decides which sends
each toast tells of, on Mac and mobile alike.
