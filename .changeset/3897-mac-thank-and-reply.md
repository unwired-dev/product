---
'@private-email/localization': patch
'@private-email/macos': patch
'@private-email/mail-core': patch
---

On the Mac, the reader's ⋯ menu offers **Thank {introducer} and Reply to {introduced}** for an introduction. It opens the Reply All Draft with a **Review these changes** card; **Apply Changes** moves the introducer to Bcc and the introduced person to To and adds the thank-you line, and the **Recipients changed** toast's **Undo**, or Command-Z, puts the Draft back (#3897). The palette adds `textOnGlass`, the review card's opaque ink, and `macCardGlassShadow`, its rim and shadow.
