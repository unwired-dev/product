---
'@private-email/macos': patch
'@private-email/mail-core': patch
---

The Mac lists Drafts on their own Drafts screen, opened from a Drafts row with their count above Settings at the bottom of the sidebar, and no longer in the Inbox list. mail-core adds `draftRowLabel`, the VoiceOver name of a Draft's row that the Mac and iPhone clients share (#3966).
