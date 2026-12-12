---
'@private-email/localization': patch
'@private-email/macos': patch
'@private-email/mail-core': patch
'@private-email/mobile': patch
---

On iPad, the reader's ⋯ menu offers **Thank {introducer} and Reply to {introduced}**, with **Moves {introducer} to Bcc** beneath it, for an introduction. It opens the Reply All Draft with a **Review these changes** card over the body; **Apply Changes** moves the introducer to Bcc and the introduced person to To and adds the thank-you line, and the **Recipients changed** toast's **Undo** puts the Draft back (#3999). `thankedIn` and `calledBy` move from the Mac app to `@private-email/mail-core/introductions`, with the `Introduced` type.
