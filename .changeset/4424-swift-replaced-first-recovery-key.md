---
'@private-email/apple': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

Stop showing an unconfirmed first Recovery Key in the Swift clients once a sync finds that another device replaced it. The old key can no longer recover the account, so the device deletes its copy and the Inbox opens (#4424).
