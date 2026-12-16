---
'@private-email/mobile': patch
'@private-email/macos': patch
---

The Swift engine keeps queued Gmail messages and their Undo deadlines across restarts. When Gmail may have accepted a message, the engine checks Sent and never automatically submits that message again.
