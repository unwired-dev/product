---
'@private-email/draft-editor': minor
'@private-email/mail-core': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

The composers on the Draft editor page open a Draft with its tables, and save and send the tables as edited there. Rewrites, translation, reply suggestions, links, the Slash Command Menu and placed images act on the text around the tables; while the selection is in a table, the Link control, Writing tools and the Slash Command Menu are unavailable. The page's `update` message carries `table` for such a selection, `knownAssets` takes and returns a body with tables, and `linkAt` finds the link the Link control edits.
