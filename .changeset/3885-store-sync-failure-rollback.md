---
'@private-email/mobile': patch
'@private-email/macos': patch
---

A device-local store commit whose flush to the drive fails after the file was replaced now tries to put the previous file back, or remove a first one, before reporting the failure. When that restore succeeds, Saved Searches, Pins, Mail Templates, Send Reminders, Drafts and the mail caches no longer report "not saved" for a change a later read shows as applied (#3885).
