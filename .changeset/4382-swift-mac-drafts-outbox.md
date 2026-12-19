---
'@private-email/localization': patch
'@private-email/macos': patch
---

In the Swift client on the Mac, Drafts shows overdue and upcoming Send Reminders, with the Drafts that need attention first, and says when notifications are off. One click shows a Draft in the reader; a double-click, Return or a click on its text edits it. The Outbox says why a message was not sent and offers **Edit Draft**, **Try Again** and **Delete**. Try Again sends the message as a new attempt with Send's checks and its Undo time. Deleting a message, and any action on one whose delivery is unknown, asks first (#4382).
