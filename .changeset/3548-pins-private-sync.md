---
'@private-email/mail-core': patch
'@private-email/mobile': patch
'@private-email/macos': patch
---

Pins synchronize through Private Sync: each Mailbox Connection's Pins and Unpins reach the account's other Trusted Devices as one sealed record, the later change winning per Thread and an Unpin winning at the same instant. A change made offline is published at the next synchronization after Product Sync is back, such as when the Inbox opens or returns to the foreground (#3548).
