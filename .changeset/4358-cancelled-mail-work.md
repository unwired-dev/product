---
'@private-email/mobile': patch
'@private-email/macos': patch
---

Cancelled mail work in the Swift client stops promptly. A cancelled action, category change or message read leaves its queue at once instead of waiting for the work ahead of it, and a refresh or history download stops when nothing waits for it any more. A cancelled search of saved mail no longer returns a partial result, and push wakes and remote image requests end their timers when they finish.
