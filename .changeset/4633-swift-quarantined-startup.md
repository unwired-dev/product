---
'@private-email/apple': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

One mailbox whose Mail Profile is not available no longer stops mail for the whole Product Account in the Swift clients. The other mailboxes load, sync and send. That mailbox keeps syncing and sending too, but no Mail Profile shows its mail, badge count or alerts until its Mail Profile is available again (#4633).
