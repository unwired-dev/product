---
'@private-email/mobile': patch
'@private-email/macos': patch
---

The Swift client reads its Keychain items in the background at launch and keeps them in memory, updating them on every write, so sending, Drafts, preferences and push wakes usually read them without waiting on the Keychain on the main thread. iOS drops that copy while the device is locked and reads the items again in the background after unlock; a read in the moments before that finishes, such as an early push wake, still queries the Keychain. The Swift client also looks up notification sounds and prepares the synthetic pilot off the main thread, and reads its interface text once per launch rather than for every window.
