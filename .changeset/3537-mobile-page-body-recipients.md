---
'@private-email/mobile': patch
'@private-email/mail-core': patch
---

On iPhone and iPad, the Draft editor page opens the current composer's Recipient Suggestions when `@` is typed at a paragraph start or after whitespace. The menu hangs under the `@`'s line, spanning the sheet on iPhone and starting under the `@` on iPad; a tap, or a hardware keyboard's arrows with Return or Tab, chooses, and Escape closes it. A choice is one page edit that adds the person to To; one Undo restores the `@` and removes that person, and Redo applies both again.

In every composer, a body holding a table no longer counts as empty, so choosing a person for an `@` there inserts their name, not the greeting.
