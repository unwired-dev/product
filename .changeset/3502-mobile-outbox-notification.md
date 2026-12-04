---
'@private-email/mobile': patch
'@private-email/mail-core': minor
---

On iPhone and iPad, a send refused or left uncertain while the app is not
active posts a system notification, "Message wasn’t sent" or "Sending status
unknown", with nothing of the message; tapping it opens the sending Mail
Profile's Outbox. Mail-core adds `followOutboxNotifications`, the host's
`followOutboxNotifications` and the `postOutboxNotification` native call.
