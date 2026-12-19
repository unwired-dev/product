---
'@private-email/mobile': patch
'@private-email/macos': patch
---

In the Swift client, choosing Discard on “Recover unsaved message?” for a new message no longer leaves an empty “No subject” Draft in Drafts or syncs it to your other devices. A Draft saved with content returns to its saved version, as before, and a Draft open in another window, or changed on another device that this one has received, stays (#4386).
