---
'@private-email/mobile': patch
'@private-email/macos': patch
---

A device-local store commit whose flush to the drive fails after the file was replaced now puts the previous file back, or removes a first one, before reporting the failure. Saved Searches, Pins, Mail Templates, Send Reminders, Drafts and the mail caches no longer report "not saved" for a change a later read shows as applied (#3885).
