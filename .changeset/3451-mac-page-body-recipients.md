---
'@private-email/macos': patch
'@private-email/draft-editor': patch
---

On the Mac, the Draft editor page opens the Mac composer's Recipient Suggestions when `@` is typed at a paragraph start or after whitespace. The menu hangs under the `@`, whose line the page now reports, the page hands it Return, Tab, the arrows and Escape (only Escape for No Matches), and a choice is one page edit that adds the person to To; one Undo restores the `@` and removes that person, and Redo applies both again.
