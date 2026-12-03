---
'@private-email/mobile': patch
'@private-email/macos': patch
---

Opening a cached mailbox no longer freezes the app while a background save holds private storage (#3349). Private storage reads and writes run on one queue of their own, off the main thread and Swift's shared worker threads, and a storage lock interrupted by a signal is retried instead of failing.
