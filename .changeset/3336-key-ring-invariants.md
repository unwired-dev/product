---
'@private-email/mobile': patch
'@private-email/macos': patch
---

Recovery, enrollment and Device Revocation now refuse a Private Sync key ring with an epoch below 1, a repeated epoch, a key that is not 256 bits or a current epoch that is not the newest. A removal's ring must also move to a newer epoch than the device holds and keep the earliest epoch's key, which derives every record identifier (#3336).
