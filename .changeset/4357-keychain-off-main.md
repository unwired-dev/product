---
'@private-email/mobile': patch
'@private-email/macos': patch
---

The vault keeps a copy of the Keychain items it has read or written, and the Swift client reads them in the background at launch, so sending, Drafts, preferences and push wakes no longer wait on the Keychain on the main thread. iOS drops the copy while the device is locked. The Swift client also looks up notification sounds and prepares the synthetic pilot off the main thread, and reads its interface text once per launch rather than for every window.
