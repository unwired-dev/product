---
'@private-email/macos': patch
'@private-email/mail-core': patch
---

Mac composers: once Save Drafts in the Inbox stores a version an open composer or Draft editor page holds, the composer removes its recovery record and Close no longer asks to save it, as on iPhone and iPad. A Save the store declines keeps the composer's edits unsaved. A recovery record stays while any other open editor that wrote it may still need it, as after a conflict moves two windows on one Draft to a copy (#3409).
