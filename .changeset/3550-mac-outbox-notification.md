---
'@private-email/macos': patch
'@private-email/mail-core': patch
---

On the Mac, a send refused or left uncertain while Unwired Mail is not the
active application posts a system notification, "Message wasn’t sent" or
"Sending status unknown", with nothing of the message; clicking it shows the
sending Mail Profile's Outbox in an Inbox window. Mail-core's
`followOpenedNotifications` takes `openOutbox` for a tapped Outbox notification.
Clicking any notification while Unwired Mail is hidden or its Inbox window is
minimized now brings that window back instead of opening a second one.
